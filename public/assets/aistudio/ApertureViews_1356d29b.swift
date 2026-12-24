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
                    .shadow(color: .black.opacity(0.45), radius: 4, y: 2)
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
                            if let tiff = im.tiffRepresentation, let rep = NSBitmapImageRep(data: tiff),
                               let jpg = rep.representation(using: .jpeg, properties: [.compressionFactor: 0.82]) {
                                DispatchQueue.global(qos: .utility).async { try? jpg.write(to: dURL, options: .atomic) }
                            }
                        }
                    }
                }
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
                opts.resizeMode = .fast
                opts.isNetworkAccessAllowed = true
                PHImageManager.default().requestImage(for: asset, targetSize: CGSize(width: 220, height: 220), contentMode: .aspectFill, options: opts) { im, _ in
                    if let im {
                        GridThumbCache.shared.setObject(im, forKey: key)
                        self.img = im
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
        UserDefaults.standard.stringArray(forKey: "ApertureMetaKW_" + assetID) ?? store.exifInfo.keywords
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
                    infoRow("Lensfun", store.recipe.manualLens ?? store.lensProfileText)
                }
                Divider()
                VStack(alignment: .leading, spacing: 6) {
                    Text("KEYWORDS").font(.caption2.bold()).foregroundColor(.orange)
                    TextField("Add keyword...", text: $newKeyword).textFieldStyle(.roundedBorder).font(.caption2).onSubmit {
                        let k = newKeyword.trimmingCharacters(in: .whitespacesAndNewlines)
                        guard !k.isEmpty, !assetID.isEmpty else { return }
                        var cur = savedKeywords; if !cur.contains(k) { cur.append(k); UserDefaults.standard.set(cur, forKey: "ApertureMetaKW_" + assetID); store.exifInfo.keywords = cur }
                        newKeyword = ""
                    }
                    if !savedKeywords.isEmpty {
                        FlowKeywordLayout(spacing: 4) {
                            ForEach(savedKeywords, id: \.self) { kw in
                                HStack(spacing: 3) {
                                    Text(kw).font(.system(size: 10))
                                    Button(action: { var cur = savedKeywords; cur.removeAll { $0 == kw }; UserDefaults.standard.set(cur, forKey: "ApertureMetaKW_" + assetID); store.exifInfo.keywords = cur }) { Image(systemName: "xmark").font(.system(size: 8)) }.buttonStyle(.plain)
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
        CLGeocoder().reverseGeocodeLocation(CLLocation(latitude: lat, longitude: lon)) { marks, _ in
            if let m = marks?.first { let parts = [m.locality, m.administrativeArea, m.country].compactMap { $0 }; DispatchQueue.main.async { self.placeLabel = parts.joined(separator: ", ") } }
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
    @State private var showLibraryDoctorSheet = false
    @State private var optLight = true
    @State private var optColor = false
    @State private var optBW = false
    @State private var wbMode = 0
    @State private var aiDenoiseModel: String = "NAFNet"
    @State private var aiDenoiseLuma: Double = 0.85
    @State private var aiDenoiseChroma: Double = 1.0
    @State private var expandedPanels: Set<String> = ["light", "wb"]
    @AppStorage("adjustmentsSoloMode") private var soloMode: Bool = false
    @AppStorage("adjustmentsPanelOrder") private var panelOrderRaw: String = "light,color,bw,wb,curves,def,retouch,masks,sharpen,denoise,raw,lensfun"
    @State private var draggingPanelID: String? = nil

    private static let defaultPanelOrder = ["light","color","bw","wb","curves","def","retouch","masks","sharpen","denoise","raw","lensfun"]
    private var orderedPanels: [String] {
        let saved = panelOrderRaw.split(separator: ",").map(String.init)
        var res = saved.filter { Self.defaultPanelOrder.contains($0) }
        for id in Self.defaultPanelOrder where !res.contains(id) { res.append(id) }
        return res
    }
    private func movePanel(from src: String, to dst: String) {
        guard src != dst else { return }
        var cur = orderedPanels
        guard let i = cur.firstIndex(of: src), let j = cur.firstIndex(of: dst) else { return }
        cur.insert(cur.remove(at: i), at: j)
        withAnimation(.easeInOut(duration: 0.18)) { panelOrderRaw = cur.joined(separator: ",") }
    }
    private func expandAllPanels() {
        soloMode = false
        withAnimation(.easeInOut(duration: 0.18)) { expandedPanels = Set(Self.defaultPanelOrder) }
    }
    private func collapseAllPanels() {
        withAnimation(.easeInOut(duration: 0.18)) { expandedPanels.removeAll() }
    }
    private func toggleSoloModeAperture() {
        soloMode.toggle()
        if soloMode {
            let first = orderedPanels.first(where: { expandedPanels.contains($0) }) ?? orderedPanels.first ?? "light"
            withAnimation(.easeInOut(duration: 0.18)) { expandedPanels = [first] }
        }
    }
    private func togglePanel(_ id: String) {
        withAnimation(.easeInOut(duration: 0.16)) {
            if soloMode {
                if expandedPanels.contains(id) { expandedPanels.remove(id) } else { expandedPanels = [id] }
            } else {
                if expandedPanels.contains(id) { expandedPanels.remove(id) } else { expandedPanels.insert(id) }
            }
        }
    }
    private func bindingForPanel(_ id: String) -> Binding<Bool> {
        Binding(
            get: { expandedPanels.contains(id) },
            set: { open in
                if soloMode { expandedPanels = open ? [id] : [] }
                else if open { expandedPanels.insert(id) }
                else { expandedPanels.remove(id) }
            }
        )
    }
    @State private var showLensPicker = false
    @State private var lensSearchText = ""
    @State private var cachedLenses: [String] = []
    @State private var showInfo = false
    @State private var stashedRecipes: [String: EditRecipe] = [:]
    private func toggleSection(_ key: String, isActive: Bool, zeroOut: () -> Void, restore: (EditRecipe) -> Void) {
        if isActive { stashedRecipes[key] = store.recipe; zeroOut() }
        else if let saved = stashedRecipes[key] { restore(saved) }
        store.renderPreview()
    }

    private var isLightActive: Bool {
        abs(store.recipe.brilliance) > 0.004 || abs(store.recipe.exposure) > 0.004 || abs(store.recipe.highlights) > 0.004 || abs(store.recipe.shadows) > 0.004 || abs(store.recipe.brightness) > 0.004 || abs(store.recipe.contrast - 1.0) > 0.004 || abs(store.recipe.blackPoint) > 0.004
    }
    private var isColorActive: Bool { abs(store.recipe.saturation - 1.0) > 0.004 || abs(store.recipe.vibrance) > 0.004 }
    private var isWBActive: Bool { abs(store.recipe.warmth - 6500.0) > 5.0 || abs(store.recipe.tint) > 0.4 }

    var body: some View {
        VStack(spacing: 0) {
            HStack(spacing: 9) {
                Button(action: { showInfo.toggle() }) { Image(systemName: "info.circle").font(.system(size: 13.5)).foregroundColor(showInfo ? .blue : .secondary) }.buttonStyle(.plain).help("Info")
                Button(action: { store.toggleFavorite() }) { Image(systemName: (store.selectedAsset?.isFavorite ?? false) ? "heart.fill" : "heart").font(.system(size: 13.5)).foregroundColor((store.selectedAsset?.isFavorite ?? false) ? .red : .secondary) }.buttonStyle(.plain).help("Favorite")
                Button(action: { store.setRating(store.recipe.rating == 5 ? 0 : 5) }) { Image(systemName: store.recipe.rating > 0 ? "star.fill" : "star").font(.system(size: 13.5)).foregroundColor(store.recipe.rating > 0 ? .yellow : .secondary) }.buttonStyle(.plain).help("Rate 5 Stars")
                Button(action: { store.autoEnhance() }) { Image(systemName: "wand.and.stars").font(.system(size: 13.5)).foregroundColor(.secondary) }.buttonStyle(.plain).help("Auto Enhance")
                Button(action: { showLibraryDoctorSheet = true }) { Image(systemName: "stethoscope").font(.system(size: 13.5)).foregroundColor(.orange) }.buttonStyle(.plain).help("Library Health & Preview Rebuild")
                    .sheet(isPresented: $showLibraryDoctorSheet) { ApertureLibraryDoctorView().environmentObject(store) }
                Divider().frame(height: 14).opacity(0.35)
                Button(action: { expandAllPanels() }) { Image(systemName: "rectangle.expand.vertical").font(.system(size: 13)).foregroundColor(.secondary) }.buttonStyle(.plain).help("Expand All Adjustments")
                Button(action: { collapseAllPanels() }) { Image(systemName: "rectangle.compress.vertical").font(.system(size: 13)).foregroundColor(.secondary) }.buttonStyle(.plain).help("Collapse All Adjustments")
                Button(action: { toggleSoloModeAperture() }) { Image(systemName: soloMode ? "1.circle.fill" : "1.circle").font(.system(size: 13.5)).foregroundColor(soloMode ? .orange : .secondary) }.buttonStyle(.plain).help("Solo Mode (only one open at a time)")
                Button(action: { withAnimation { panelOrderRaw = Self.defaultPanelOrder.joined(separator: ",") } }) { Image(systemName: "arrow.counterclockwise").font(.system(size: 12.5)).foregroundColor(.secondary) }.buttonStyle(.plain).help("Reset Panel Order")
                Spacer(minLength: 0)
            }.frame(height: 28).padding(.horizontal, 12).padding(.vertical, 6)
            .onChange(of: store.selectedAsset?.localIdentifier) { stashedRecipes.removeAll() }
            Divider().opacity(0.4)

            // A fixed-height container: the histogram renders into this box and cannot change the
            // height of anything around it, so dragging a slider can no longer move the scroll view
            // below it. (It used to grow and push the panel down, then shrink back the moment the
            // drag began — the scroll view jumped and the content slide by ~15pt.)
            // The histogram used to be the first item inside the ScrollView, so while a slider
            // rendered the histogram box changed height, pushed the stack down, and the scroll view
            // scrolled itself while you dragged — the "jumping to the top" you saw. It is pinned
            // outside the scroll view now, in a box of its own, so a drag cannot move it.
            StudioEVHistogramView(store: store)
                .frame(height: 112, alignment: .top)
                .padding(.horizontal, 12)
                .padding(.top, 8)
                .padding(.bottom, 4)
                .clipped()

            Divider().opacity(0.35)

            ScrollView(.vertical, showsIndicators: true) {
                VStack(alignment: .leading, spacing: 6) {

                    if store.selectedAsset?.mediaType == .video {
                        VStack(alignment: .leading, spacing: 6) {
                            HStack {
                                Label("Video Trim", systemImage: "scissors")
                                    .font(.system(size: 12, weight: .semibold))
                                Spacer()
                                Button("Reset") {
                                    store.recipe.videoTrimStart = 0.0
                                    store.recipe.videoTrimEnd = 1.0
                                    store.setVideoSpeed(1.0)
                                    store.recipe.videoVolume = 1.0
                                    store.recipe.videoMuted = false
                                    store.updateVideoAudio()
                                    store.recipe.videoRotation = 0
                                    store.recipe.videoFlipH = false
                                    store.recipe.videoFlipV = false
                                    store.seekVideo(toNormalized: 0.0)
                                    store.renderPreview()
                                }
                                .font(.system(size: 10)).buttonStyle(.plain).foregroundColor(.accentColor)
                            }
                            let dur = max(0.1, store.videoDuration)
                            HStack {
                                Text(String(format: "Start: %.1fs", dur * store.recipe.videoTrimStart))
                                    .font(.system(size: 10, design: .monospaced)).foregroundColor(.secondary)
                                Spacer()
                                Text(String(format: "End: %.1fs", dur * store.recipe.videoTrimEnd))
                                    .font(.system(size: 10, design: .monospaced)).foregroundColor(.secondary)
                            }
                            Slider(value: Binding(
                                get: { store.recipe.videoTrimStart },
                                set: { v in
                                    store.recipe.videoTrimStart = min(v, store.recipe.videoTrimEnd - 0.02)
                                    store.seekVideo(toNormalized: store.recipe.videoTrimStart)
                                }
                            ), in: 0...0.98) { editing in if !editing { store.renderPreview() } }
                            Slider(value: Binding(
                                get: { store.recipe.videoTrimEnd },
                                set: { v in
                                    store.recipe.videoTrimEnd = max(v, store.recipe.videoTrimStart + 0.02)
                                    store.seekVideo(toNormalized: store.recipe.videoTrimEnd)
                                }
                            ), in: 0.02...1.0) { editing in if !editing { store.renderPreview() } }
                            Divider().opacity(0.3).padding(.vertical, 2)
                            HStack(spacing: 4) {
                                Text("Speed").font(.system(size: 10, weight: .semibold)).foregroundColor(.secondary)
                                Spacer()
                                ForEach([0.25, 0.5, 1.0, 1.5, 2.0], id: \.self) { spd in
                                    Button(spd == 1.0 ? "1x" : String(format: "%.2gx", spd)) {
                                        store.setVideoSpeed(spd)
                                    }
                                    .font(.system(size: 10, weight: abs(store.recipe.videoSpeed - spd) < 0.01 ? .bold : .regular))
                                    .padding(.horizontal, 6).padding(.vertical, 3)
                                    .background(abs(store.recipe.videoSpeed - spd) < 0.01 ? Color.orange : Color.white.opacity(0.08))
                                    .foregroundColor(.white)
                                    .cornerRadius(4)
                                    .buttonStyle(.plain)
                                }
                            }

                            HStack(spacing: 6) {
                                Button(action: {
                                    store.recipe.videoMuted.toggle()
                                    store.updateVideoAudio()
                                }) {
                                    Image(systemName: store.recipe.videoMuted || store.recipe.videoVolume <= 0.01 ? "speaker.slash.fill" : "speaker.wave.2.fill")
                                        .font(.system(size: 11))
                                        .foregroundColor(store.recipe.videoMuted ? .red : .orange)
                                        .frame(width: 22, height: 20)
                                }
                                .buttonStyle(.bordered)
                                .controlSize(.small)
                                .help(store.recipe.videoMuted ? "Unmute Audio" : "Mute Audio")

                                Slider(value: Binding(
                                    get: { store.recipe.videoMuted ? 0.0 : store.recipe.videoVolume },
                                    set: { v in
                                        store.recipe.videoMuted = (v <= 0.005)
                                        store.recipe.videoVolume = v
                                        store.updateVideoAudio()
                                    }
                                ), in: 0...1)
                                .controlSize(.small)

                                Text(store.recipe.videoMuted ? "Mute" : "\(Int(store.recipe.videoVolume * 100))%")
                                    .font(.system(size: 10, design: .monospaced))
                                    .foregroundColor(.secondary)
                                    .frame(width: 34, alignment: .trailing)
                            }
                            .padding(.top, 2)

                            HStack(spacing: 6) {
                                Text("Transform").font(.system(size: 10, weight: .semibold)).foregroundColor(.secondary)
                                Spacer()
                                Button(action: {
                                    store.recipe.videoRotation = (store.recipe.videoRotation + 90) % 360
                                    store.renderPreview()
                                }) {
                                    HStack(spacing: 3) {
                                        Image(systemName: "rotate.right")
                                        Text("\(store.recipe.videoRotation)°")
                                    }
                                    .font(.system(size: 10, weight: .medium))
                                }
                                .buttonStyle(.bordered).controlSize(.small)
                                .help("Rotate Video 90° Clockwise")

                                Button(action: {
                                    store.recipe.videoFlipH.toggle()
                                    store.renderPreview()
                                }) {
                                    Image(systemName: "arrow.left.and.right.righttriangle.left.righttriangle.right")
                                        .font(.system(size: 10))
                                        .foregroundColor(store.recipe.videoFlipH ? .orange : .primary)
                                }
                                .buttonStyle(.bordered).controlSize(.small)
                                .help("Flip Horizontal")

                                Button(action: {
                                    store.recipe.videoFlipV.toggle()
                                    store.renderPreview()
                                }) {
                                    Image(systemName: "arrow.up.and.down.righttriangle.up.righttriangle.down")
                                        .font(.system(size: 10))
                                        .foregroundColor(store.recipe.videoFlipV ? .orange : .primary)
                                }
                                .buttonStyle(.bordered).controlSize(.small)
                                .help("Flip Vertical")
                            }
                            .padding(.top, 2)

                            HStack(spacing: 6) {
                                Button(action: { store.stepVideoFrame(by: -1) }) {
                                    Label("1f", systemImage: "backward.frame.fill")
                                        .font(.system(size: 10, weight: .medium))
                                }
                                .buttonStyle(.bordered).controlSize(.small)
                                .help("Previous Frame (Left Arrow)")

                                Button(action: { store.stepVideoFrame(by: 1) }) {
                                    Label("1f", systemImage: "forward.frame.fill")
                                        .font(.system(size: 10, weight: .medium))
                                }
                                .buttonStyle(.bordered).controlSize(.small)
                                .help("Next Frame (Right Arrow)")

                                Spacer()

                                Button(action: { store.copyCurrentVideoFrameToClipboard() }) {
                                    Image(systemName: "doc.on.clipboard")
                                }
                                .buttonStyle(.bordered).controlSize(.small)
                                .help("Copy Current Frame")

                                Button(action: { store.saveCurrentVideoFrameToLibrary() }) {
                                    Image(systemName: "camera.aperture")
                                }
                                .buttonStyle(.bordered).controlSize(.small)
                                .help("Save Still to Library")
                            }
                            .padding(.top, 2)

                            Button(action: { store.exportEditedVideoToFile() }) {
                                Label("Export Video...", systemImage: "square.and.arrow.up")
                                    .font(.system(size: 11, weight: .semibold))
                                    .frame(maxWidth: .infinity)
                            }
                            .buttonStyle(.borderedProminent)
                            .tint(.orange)
                            .controlSize(.small)
                            .padding(.top, 2)
                        }
                        .padding(10)
                        .background(Color.white.opacity(0.05))
                        .cornerRadius(8)
                        .padding(.bottom, 6)
                    }
                    ForEach(orderedPanels, id: \.self) { panelID in
                        HStack(alignment: .top, spacing: 4) {
                            Image(systemName: "line.3.horizontal")
                                .font(.system(size: 10))
                                .foregroundColor(.secondary.opacity(0.6))
                                .frame(width: 16, height: 24)
                                .contentShape(Rectangle())
                                .help("Drag to reorder panel")
                                .onDrag {
                                    draggingPanelID = panelID
                                    return NSItemProvider(object: panelID as NSString)
                                }
                            renderAdjustmentPanel(panelID)
                                .frame(minWidth: 0, maxWidth: .infinity, alignment: .leading)
                                .clipped()
                        }
                        .frame(minWidth: 0, maxWidth: .infinity, alignment: .leading)
                        .contentShape(Rectangle())
                        .contextMenu {
                            Button("Expand all adjustments") { expandAllPanels() }
                            Button("Collapse All Adjustments") { collapseAllPanels() }
                            Divider()
                            Button(soloMode ? "Solo Mode ✓" : "Solo Mode") { toggleSoloModeAperture() }
                            Divider()
                            Button("Reset panel order") {
                                withAnimation { panelOrderRaw = Self.defaultPanelOrder.joined(separator: ",") }
                            }
                        }
                        .opacity(draggingPanelID == panelID ? 0.55 : 1.0)
                        .onDrop(of: [.plainText, .utf8PlainText, .text], delegate: AdjustmentPanelDropDelegate(targetID: panelID, draggingID: $draggingPanelID, onMove: movePanel))
                    }
                    proAndAICardsSection
                }
                .padding(12)
                .frame(minWidth: 0, maxWidth: .infinity, alignment: .leading)
                .background(AdjustmentsVerticalScrollStabilizer(assetID: store.selectedAsset?.localIdentifier ?? "").frame(width: 0, height: 0))
                .id("adjustments_scroll_root")
            }
            .transaction { $0.animation = nil }
            Divider().opacity(0.4)
            VStack(spacing: 6) {
                Button(action: { store.resetAdjustments() }) {
                    Text("Reset Adjustments").font(.system(size: 12, weight: .medium)).foregroundColor(.white)
                        .frame(maxWidth: .infinity).padding(.vertical, 8).background(Color(white: 0.24), in: Capsule())
                }.buttonStyle(.plain)
            }.padding(.horizontal, 12).padding(.vertical, 10)
        }
        .background(Color(white: 0.15))
        .frame(minWidth: 0, maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
        .clipped()

        .sheet(isPresented: $showLensPicker) {
            VStack(alignment: .leading, spacing: 10) {
                HStack { Text("Lensfun Profile").font(.headline); Spacer(); Button("Done") { showLensPicker = false } }
                TextField("Search lens (e.g. Nikkor, Sigma, Canon)...", text: $lensSearchText).textFieldStyle(.roundedBorder)
                List(cachedLenses.filter { lensSearchText.isEmpty || $0.localizedCaseInsensitiveContains(lensSearchText) }, id: \.self) { name in
                    Button(action: {
                        store.recipe.manualLens = name
                        if store.recipe.lensCorrection < 0.01 { store.recipe.lensCorrection = 1.0 }
                        showLensPicker = false; store.renderPreview()
                    }) {
                        HStack { Text(name); Spacer(); if store.recipe.manualLens == name { Image(systemName: "checkmark").foregroundColor(.blue) } }.contentShape(Rectangle())
                    }.buttonStyle(.plain)
                }
            }.padding(16).frame(width: 440, height: 460)
        }
    }


    @ViewBuilder private func renderAdjustmentPanel(_ id: String) -> some View {
        switch id {
        case "light":
            VStack(alignment: .leading, spacing: 2) {
                        ApplePhotosSection(title: "Light", systemImage: "sun.max", isActive: isLightActive, isExpanded: bindingForPanel("light"), onToggleExpand: { togglePanel("light") }, onReset: {
                            stashedRecipes.removeValue(forKey: "light")
                            store.recipe.brilliance = 0; store.recipe.exposure = 0; store.recipe.highlights = 0.0; store.recipe.shadows = 0; store.recipe.brightness = 0; store.recipe.contrast = 1.0; store.recipe.blackPoint = 0; store.renderPreview()
                        }, onAuto: { store.autoEnhance() }, onToggleActive: {
                            toggleSection("light", isActive: isLightActive, zeroOut: {
                                store.recipe.brilliance = 0; store.recipe.exposure = 0; store.recipe.highlights = 0.0; store.recipe.shadows = 0; store.recipe.brightness = 0; store.recipe.contrast = 1.0; store.recipe.blackPoint = 0
                            }, restore: { r in
                                store.recipe.brilliance = r.brilliance; store.recipe.exposure = r.exposure; store.recipe.highlights = r.highlights; store.recipe.shadows = r.shadows; store.recipe.brightness = r.brightness; store.recipe.contrast = r.contrast; store.recipe.blackPoint = r.blackPoint
                            })
                        }) {
                            Button(action: { withAnimation { optLight.toggle() } }) {
                                HStack(spacing: 4) { Image(systemName: optLight ? "chevron.down" : "chevron.right").font(.system(size: 8, weight: .bold)); Text("Options").font(.system(size: 11)); Spacer() }.foregroundColor(.secondary)
                            }.buttonStyle(.plain).padding(.vertical, 2)
                            if optLight {
                                HStack(spacing: 6) { CanvasPickerButton(store: store, target: .blackPoint, label: "Black Pt"); CanvasPickerButton(store: store, target: .whitePoint, label: "White Pt"); Spacer() }
                                ApplePhotosGraySlider(title: "Brilliance", value: $store.recipe.brilliance, range: -1...1, defaultValue: 0, onInteractive: { store.renderPreview(isInteractive: true) }) { store.renderPreview() }
                                ApplePhotosGraySlider(title: "Exposure", value: $store.recipe.exposure, range: -3...3, defaultValue: 0, onInteractive: { store.renderPreview(isInteractive: true) }) { store.renderPreview() }
                                ApplePhotosGraySlider(title: "Highlights", value: $store.recipe.highlights, range: -1.0...1.0, defaultValue: 0.0, onInteractive: { store.renderPreview(isInteractive: true) }) { store.renderPreview() }
                                ApplePhotosGraySlider(title: "Shadows", value: $store.recipe.shadows, range: -1...1, defaultValue: 0, onInteractive: { store.renderPreview(isInteractive: true) }) { store.renderPreview() }
                                ApplePhotosGraySlider(title: "Brightness", value: $store.recipe.brightness, range: -1...1, defaultValue: 0, onInteractive: { store.renderPreview(isInteractive: true) }) { store.renderPreview() }
                                ApplePhotosGraySlider(title: "Contrast", value: $store.recipe.contrast, range: 0.5...1.6, defaultValue: 1.0, onInteractive: { store.renderPreview(isInteractive: true) }) { store.renderPreview() }
                                ApplePhotosGraySlider(title: "Black Point", value: $store.recipe.blackPoint, range: 0...0.3, defaultValue: 0, onInteractive: { store.renderPreview(isInteractive: true) }) { store.renderPreview() }
                                ApplePhotosGraySlider(title: "HDR / EDR", value: $store.recipe.rawEDRAmount, range: 0...2.0, defaultValue: 0, onInteractive: { store.renderPreview(isInteractive: true) }) { store.renderPreview() }
                            }
                        }
                        Divider().opacity(0.3)
            }
        case "color":
            VStack(alignment: .leading, spacing: 2) {
                        ApplePhotosSection(title: "Color", systemImage: "paintpalette", isActive: isColorActive, isExpanded: bindingForPanel("color"), onToggleExpand: { togglePanel("color") }, onReset: {
                            stashedRecipes.removeValue(forKey: "color")
                            store.recipe.saturation = 1.0; store.recipe.vibrance = 0; store.renderPreview()
                        }, onAuto: { store.autoEnhance() }, onToggleActive: {
                            toggleSection("color", isActive: isColorActive, zeroOut: {
                                store.recipe.saturation = 1.0; store.recipe.vibrance = 0
                            }, restore: { r in
                                store.recipe.saturation = r.saturation; store.recipe.vibrance = r.vibrance
                            })
                        }) {
                            Button(action: { withAnimation { optColor.toggle() } }) {
                                HStack(spacing: 4) { Image(systemName: optColor ? "chevron.down" : "chevron.right").font(.system(size: 8, weight: .bold)); Text("Options").font(.system(size: 11)); Spacer() }.foregroundColor(.secondary)
                            }.buttonStyle(.plain).padding(.vertical, 2)
                            if optColor {
                                ApplePhotosGraySlider(title: "Saturation", value: $store.recipe.saturation, range: 0...2, defaultValue: 1.0, onInteractive: { store.renderPreview(isInteractive: true) }) { store.renderPreview() }
                                ApplePhotosGraySlider(title: "Vibrance", value: $store.recipe.vibrance, range: -1...1, defaultValue: 0, onInteractive: { store.renderPreview(isInteractive: true) }) { store.renderPreview() }
                            }
                        }
                        Divider().opacity(0.3)
            }
        case "bw":
            VStack(alignment: .leading, spacing: 2) {
                        ApplePhotosSection(title: "Black & White", systemImage: "circle.lefthalf.filled", isActive: store.recipe.bwEnabled, isExpanded: bindingForPanel("bw"), onToggleExpand: { togglePanel("bw") }, onReset: {
                            stashedRecipes.removeValue(forKey: "bw")
                            store.recipe.bwEnabled = false; store.recipe.bwIntensity = 1.0; store.renderPreview()
                        }, onAuto: { store.recipe.bwEnabled = true; store.recipe.bwIntensity = 1.0; store.renderPreview() }, onToggleActive: {
                            toggleSection("bw", isActive: store.recipe.bwEnabled, zeroOut: {
                                store.recipe.bwEnabled = false
                            }, restore: { r in
                                store.recipe.bwEnabled = true; store.recipe.bwIntensity = r.bwIntensity
                            })
                        }) {
                            Button(action: { withAnimation { optBW.toggle() } }) {
                                HStack(spacing: 4) { Image(systemName: optBW ? "chevron.down" : "chevron.right").font(.system(size: 8, weight: .bold)); Text("Options").font(.system(size: 11)); Spacer() }.foregroundColor(.secondary)
                            }.buttonStyle(.plain).padding(.vertical, 2)
                            if optBW {
                                ApplePhotosGraySlider(title: "Intensity", value: $store.recipe.bwIntensity, range: -1.0...1.0, defaultValue: 0.0, onInteractive: { store.recipe.bwEnabled = true; store.renderPreview(isInteractive: true) }) { store.renderPreview() }
                            }
                        }
                        Divider().opacity(0.3)
            }
        case "wb":
            VStack(alignment: .leading, spacing: 2) {
                        ApplePhotosSection(title: "White Balance", systemImage: "eyedropper.halffull", isActive: isWBActive, isExpanded: bindingForPanel("wb"), onToggleExpand: { togglePanel("wb") }, onReset: {
                            stashedRecipes.removeValue(forKey: "wb")
                            store.recipe.warmth = 6500.0; store.recipe.tint = 0; store.renderPreview()
                        }, onAuto: { store.autoWhiteBalance() }, onToggleActive: {
                            toggleSection("wb", isActive: isWBActive, zeroOut: {
                                store.recipe.warmth = 6500.0; store.recipe.tint = 0
                            }, restore: { r in
                                store.recipe.warmth = r.warmth; store.recipe.tint = r.tint
                            })
                        }) {
                            HStack(spacing: 8) {
                                Button(action: { store.isPickingWhiteBalance.toggle(); if store.isPickingWhiteBalance { store.isPickingHSLColor = false; store.isPickingTargetColor = false; store.activeBrushTool = 0 } }) {
                                    Image(systemName: "eyedropper").font(.system(size: 11, weight: .medium)).foregroundColor(store.isPickingWhiteBalance ? .black : .white)
                                        .frame(width: 26, height: 24).background(store.isPickingWhiteBalance ? Color.yellow : Color(white: 0.22), in: RoundedRectangle(cornerRadius: 5))
                                }.buttonStyle(.plain)
                                Picker("", selection: $store.wbPickerMode) {
                                    Text("Neutral Gray").tag(0); Text("Skin Tone").tag(1); Text("Temperature & Tint").tag(2)
                                }.labelsHidden().pickerStyle(.menu).controlSize(.small)
                            }
                            ApplePhotosGraySlider(title: "Tint", value: $store.recipe.tint, range: -100...100, defaultValue: 0, onInteractive: { store.renderPreview(isInteractive: true) }) { store.renderPreview() }
                            ApplePhotosGraySlider(title: "Warmth", value: $store.recipe.warmth, range: 3000...10000, defaultValue: 6500.0, onInteractive: { store.renderPreview(isInteractive: true) }) { store.renderPreview() }
                        }
                        Divider().opacity(0.3)
            }
        case "curves":
            VStack(alignment: .leading, spacing: 2) {
                        ApplePhotosSection(title: "Curves", systemImage: "point.topleft.down.curvedto.point.bottomright.up", isActive: abs(store.recipe.curveShadows - 0.25) > 0.004 || abs(store.recipe.curveMidtones - 0.50) > 0.004 || abs(store.recipe.curveHighlights - 0.75) > 0.004, isExpanded: bindingForPanel("curves"), onToggleExpand: { togglePanel("curves") }, onReset: {
                            stashedRecipes.removeValue(forKey: "curves")
                            store.recipe.curveShadows = 0.25; store.recipe.curveMidtones = 0.50; store.recipe.curveHighlights = 0.75; store.renderPreview()
                        }, onToggleActive: {
                            let active = abs(store.recipe.curveShadows - 0.25) > 0.004 || abs(store.recipe.curveMidtones - 0.50) > 0.004 || abs(store.recipe.curveHighlights - 0.75) > 0.004
                            toggleSection("curves", isActive: active, zeroOut: {
                                store.recipe.curveShadows = 0.25; store.recipe.curveMidtones = 0.50; store.recipe.curveHighlights = 0.75
                            }, restore: { r in
                                store.recipe.curveShadows = r.curveShadows; store.recipe.curveMidtones = r.curveMidtones; store.recipe.curveHighlights = r.curveHighlights
                            })
                        }) {
                            HStack { CanvasPickerButton(store: store, target: .toneCurveTAT, label: "Sample Tone"); Spacer() }
                            InteractiveToneCurveView(store: store)
                            ApplePhotosGraySlider(title: "Shadows", value: $store.recipe.curveShadows, range: 0.05...0.45, defaultValue: 0.25, onInteractive: { store.renderPreview(isInteractive: true) }) { store.renderPreview() }
                            ApplePhotosGraySlider(title: "Midtones", value: $store.recipe.curveMidtones, range: 0.25...0.75, defaultValue: 0.50, onInteractive: { store.renderPreview(isInteractive: true) }) { store.renderPreview() }
                            ApplePhotosGraySlider(title: "Highlights", value: $store.recipe.curveHighlights, range: 0.55...0.95, defaultValue: 0.75, onInteractive: { store.renderPreview(isInteractive: true) }) { store.renderPreview() }
                        }
                        Divider().opacity(0.3)
            }
        case "def":
            VStack(alignment: .leading, spacing: 2) {
                        ApplePhotosSection(title: "Definition", systemImage: "triangle.righthalf.filled", isActive: store.recipe.definition > 0.004, isExpanded: bindingForPanel("def"), onToggleExpand: { togglePanel("def") }, onReset: { stashedRecipes.removeValue(forKey: "def"); store.recipe.definition = 0; store.renderPreview() }, onToggleActive: {
                            toggleSection("def", isActive: store.recipe.definition > 0.004, zeroOut: { store.recipe.definition = 0 }, restore: { store.recipe.definition = $0.definition })
                        }) {
                            ApplePhotosGraySlider(title: "Definition", value: $store.recipe.definition, range: 0...1.5, defaultValue: 0, onInteractive: { store.renderPreview(isInteractive: true) }) { store.renderPreview() }
                        }
                        Divider().opacity(0.3)
            }
        case "retouch":
            VStack(alignment: .leading, spacing: 2) {
                        ApplePhotosSection(title: "Retouch & Brushes", systemImage: "paintbrush.pointed", isActive: !store.recipe.spots.isEmpty || !store.recipe.strokes.isEmpty || store.activeBrushTool > 0, isExpanded: bindingForPanel("retouch"), onToggleExpand: { togglePanel("retouch") }, onReset: {
                            stashedRecipes.removeValue(forKey: "retouch")
                            store.recipe.spots.removeAll(); store.recipe.strokes.removeAll(); store.activeBrushTool = 0; store.renderPreview()
                        }, onToggleActive: {
                            let active = !store.recipe.spots.isEmpty || !store.recipe.strokes.isEmpty
                            toggleSection("retouch", isActive: active, zeroOut: {
                                store.recipe.spots.removeAll(); store.recipe.strokes.removeAll()
                            }, restore: { r in
                                store.recipe.spots = r.spots; store.recipe.strokes = r.strokes
                            })
                        }) {
                            HStack(spacing: 6) {
                                let isDodge = store.activeBrushTool == 2 && store.selectedBrushEffect == .dodge
                                let isBurn = store.activeBrushTool == 2 && store.selectedBrushEffect == .burn
                                Button(action: {
                                    if isDodge { store.activeBrushTool = 0 }
                                    else { store.selectedBrushEffect = .dodge; store.activeBrushTool = 2 }
                                }) {
                                    Label(isDodge ? "Dodge ON" : "Dodge (+)", systemImage: "sun.max.fill")
                                }
                                .buttonStyle(.borderedProminent).controlSize(.small).tint(isDodge ? .orange : .gray.opacity(0.35))

                                Button(action: {
                                    if isBurn { store.activeBrushTool = 0 }
                                    else { store.selectedBrushEffect = .burn; store.activeBrushTool = 2 }
                                }) {
                                    Label(isBurn ? "Burn ON" : "Burn (-)", systemImage: "moon.fill")
                                }
                                .buttonStyle(.borderedProminent).controlSize(.small).tint(isBurn ? .orange : .gray.opacity(0.35))
                            }
                            HStack(spacing: 6) {
                                Button(action: { store.activeBrushTool = store.activeBrushTool == 1 ? 0 : 1 }) { Label(store.activeBrushTool == 1 ? "Spot Heal ON" : "Spot Heal", systemImage: "bandage") }.buttonStyle(.borderedProminent).controlSize(.small).tint(store.activeBrushTool == 1 ? .orange : .gray.opacity(0.35))
                                Button(action: { store.activeBrushTool = store.activeBrushTool == 2 ? 0 : 2 }) { Label(store.activeBrushTool == 2 ? "Brush ON" : "Brush", systemImage: "paintbrush") }.buttonStyle(.borderedProminent).controlSize(.small).tint(store.activeBrushTool == 2 ? .orange : .gray.opacity(0.35))
                            }
                            if store.activeBrushTool == 2 {
                                Picker("Effect", selection: $store.selectedBrushEffect) { ForEach(BrushEffect.allCases, id: \.self) { e in Text(e.rawValue).tag(e) } }.labelsHidden().controlSize(.mini)
                            }
                            HStack(spacing: 6) {
                                Button(action: { store.brushRadius = max(0.005, store.brushRadius - 0.01) }) {
                                    Label("Smaller ([)", systemImage: "minus.magnifyingglass").font(.caption2)
                                }
                                .buttonStyle(.bordered).controlSize(.mini)
                                Spacer()
                                Text("Size: \(Int((store.brushRadius * 100).rounded()))%").font(.caption2.monospacedDigit()).foregroundColor(.secondary)
                                Spacer()
                                Button(action: { store.brushRadius = min(0.30, store.brushRadius + 0.01) }) {
                                    Label("Larger (])", systemImage: "plus.magnifyingglass").font(.caption2)
                                }
                                .buttonStyle(.bordered).controlSize(.mini)
                            }
                            ApplePhotosGraySlider(title: "Brush Size", value: $store.brushRadius, range: 0.005...0.30, defaultValue: 0.04) {}
                            ApplePhotosGraySlider(title: "Strength", value: $store.brushStrength, range: 0.1...1.0, defaultValue: 0.5) {}
                            Divider().opacity(0.25)
                            ApplePhotosGraySlider(title: "Auto-Dust Sensitivity", value: $store.dustSensitivity, range: 0.1...1.0, defaultValue: 0.65) {}
                            HStack(spacing: 6) {
                                Button(action: { store.autoDetectDust() }) { Label("Auto-Remove Dust", systemImage: "wand.and.stars") }.controlSize(.mini).tint(.orange)
                                Button(action: { store.batchAutoDetectDust() }) { Label("Batch (\(max(1, store.selectedAssetIDs.count)))", systemImage: "square.stack.3d.up") }.controlSize(.mini)
                            }
                            if !store.recipe.spots.isEmpty || !store.recipe.strokes.isEmpty {
                                HStack(spacing: 6) {
                                    if !store.recipe.spots.isEmpty {
                                        Button("Undo Spot (\(store.recipe.spots.count))") {
                                            store.recipe.spots.removeLast(); store.renderPreview()
                                        }.controlSize(.mini)
                                    }
                                    if !store.recipe.strokes.isEmpty {
                                        Button("Undo Brush (\(store.recipe.strokes.count))") {
                                            store.recipe.strokes.removeLast(); store.cleanUpCache.removeAll(); store.renderPreview()
                                        }.controlSize(.mini)
                                    }
                                }
                            }
                        }
                        Divider().opacity(0.3)
            }
        case "masks":
            VStack(alignment: .leading, spacing: 2) {
                        ApplePhotosSection(title: "AI Masks", systemImage: "person.crop.rectangle", isActive: !store.recipe.aiMasks.isEmpty, isExpanded: bindingForPanel("masks"), onToggleExpand: { togglePanel("masks") }, onReset: {
                            stashedRecipes.removeValue(forKey: "masks")
                            store.recipe.aiMasks.removeAll(); store.renderPreview()
                        }, onToggleActive: {
                            toggleSection("masks", isActive: !store.recipe.aiMasks.isEmpty, zeroOut: {
                                store.recipe.aiMasks.removeAll()
                            }, restore: { r in
                                store.recipe.aiMasks = r.aiMasks
                            })
                        }) {
                            HStack(spacing: 4) {
                                ForEach(AIMaskType.allCases, id: \.self) { t in
                                    Button(t.rawValue.replacingOccurrences(of: "AI ", with: "")) { store.addAIMask(type: t) }.controlSize(.mini)
                                }
                            }
                            ForEach($store.recipe.aiMasks) { $layer in
                                VStack(alignment: .leading, spacing: 4) {
                                    HStack {
                                        Toggle(layer.name, isOn: $layer.enabled).font(.caption2.bold()).onChange(of: layer.enabled) { store.renderPreview() }
                                        Spacer()
                                        Button(action: {
                                            store.selectedMaskID = layer.id
                                            store.showMaskOverlay.toggle()
                                            store.renderPreview()
                                        }) {
                                            Image(systemName: (store.showMaskOverlay && store.selectedMaskID == layer.id) ? "eye.fill" : "eye")
                                                .font(.caption2)
                                                .foregroundColor((store.showMaskOverlay && store.selectedMaskID == layer.id) ? .orange : .secondary)
                                        }.buttonStyle(.plain).help("Show/Hide Mask Overlay")
                                        Button(action: {
                                            layer.inverted.toggle()
                                            store.selectedMaskID = layer.id
                                            store.showMaskOverlay = true
                                            store.renderPreview()
                                        }) {
                                            Label(L("Invert"), systemImage: "circle.lefthalf.striped.horizontal.inverse")
                                                .font(.caption2)
                                                .foregroundColor(layer.inverted ? .orange : .secondary)
                                        }.buttonStyle(.plain).help("Invert AI Mask")
                                        Button(action: {
                                            var copy = layer
                                            copy.id = UUID()
                                            copy.name = layer.name + " (Inv)"
                                            copy.inverted.toggle()
                                            store.recipe.aiMasks.append(copy)
                                            store.selectedMaskID = copy.id
                                            store.showMaskOverlay = true
                                            store.renderPreview()
                                        }) {
                                            Image(systemName: "square.on.square")
                                                .font(.caption2)
                                                .foregroundColor(.secondary)
                                        }.buttonStyle(.plain).help("Duplicate & Invert Mask")
                                        Button(action: { store.recipe.aiMasks.removeAll { $0.id == layer.id }; store.renderPreview() }) { Image(systemName: "trash").font(.caption2).foregroundColor(.red) }.buttonStyle(.plain)
                                    }
                                    ApplePhotosGraySlider(title: "Exposure", value: $layer.exposure, range: -2...2, defaultValue: 0, onInteractive: { if store.showMaskOverlay { store.showMaskOverlay = false }; store.renderPreview(isInteractive: true) }) { store.renderPreview() }
                                    ApplePhotosGraySlider(title: "Brilliance", value: $layer.brilliance, range: -1...1, defaultValue: 0, onInteractive: { if store.showMaskOverlay { store.showMaskOverlay = false }; store.renderPreview(isInteractive: true) }) { store.renderPreview() }
                                    ApplePhotosGraySlider(title: "Contrast", value: $layer.contrast, range: 0.5...1.6, defaultValue: 1.0, onInteractive: { if store.showMaskOverlay { store.showMaskOverlay = false }; store.renderPreview(isInteractive: true) }) { store.renderPreview() }
                                    ApplePhotosGraySlider(title: "Highlights", value: $layer.highlights, range: 0.2...1.0, defaultValue: 1.0, onInteractive: { if store.showMaskOverlay { store.showMaskOverlay = false }; store.renderPreview(isInteractive: true) }) { store.renderPreview() }
                                    ApplePhotosGraySlider(title: "Shadows", value: $layer.shadows, range: 0...1, defaultValue: 0, onInteractive: { if store.showMaskOverlay { store.showMaskOverlay = false }; store.renderPreview(isInteractive: true) }) { store.renderPreview() }
                                    ApplePhotosGraySlider(title: "Warmth", value: $layer.warmth, range: -2500...2500, defaultValue: 0, onInteractive: { if store.showMaskOverlay { store.showMaskOverlay = false }; store.renderPreview(isInteractive: true) }) { store.renderPreview() }
                                    ApplePhotosGraySlider(title: "Saturation", value: $layer.saturation, range: 0...2, defaultValue: 1.0, onInteractive: { if store.showMaskOverlay { store.showMaskOverlay = false }; store.renderPreview(isInteractive: true) }) { store.renderPreview() }
                                    ApplePhotosGraySlider(title: L("Clarity"), value: $layer.clarity, range: 0...1.5, defaultValue: 0, onInteractive: { if store.showMaskOverlay { store.showMaskOverlay = false }; store.renderPreview(isInteractive: true) }) { store.renderPreview() }
                                    ApplePhotosGraySlider(title: "Feather", value: $layer.feather, range: 0...1, defaultValue: 0.25, onInteractive: { if store.showMaskOverlay { store.showMaskOverlay = false }; store.renderPreview(isInteractive: true) }) { store.renderPreview() }
                                    ApplePhotosGraySlider(title: L("Mask Opacity"), value: $layer.opacity, range: 0...1, defaultValue: 1.0, onInteractive: { if store.showMaskOverlay { store.showMaskOverlay = false }; store.renderPreview(isInteractive: true) }) { store.renderPreview() }
                                    ApplePhotosGraySlider(title: L("Luma Min"), value: $layer.lumaMin, range: 0...1, defaultValue: 0.0, onInteractive: { if store.showMaskOverlay { store.showMaskOverlay = false }; store.renderPreview(isInteractive: true) }) { store.renderPreview() }
                                    ApplePhotosGraySlider(title: L("Luma Max"), value: $layer.lumaMax, range: 0...1, defaultValue: 1.0, onInteractive: { if store.showMaskOverlay { store.showMaskOverlay = false }; store.renderPreview(isInteractive: true) }) { store.renderPreview() }
                                }.padding(6).background(Color.white.opacity(0.05), in: RoundedRectangle(cornerRadius: 6))
                            }
                        }
                        Divider().opacity(0.3)
            }
        case "sharpen":
            VStack(alignment: .leading, spacing: 2) {
                        ApplePhotosSection(title: "Sharpen & Vignette", systemImage: "camera.aperture", isActive: store.recipe.edgeSharpen > 0.004 || store.recipe.vignette > 0.004 || abs(store.recipe.straightenAngle) > 0.05, isExpanded: bindingForPanel("sharpen"), onToggleExpand: { togglePanel("sharpen") }, onReset: { stashedRecipes.removeValue(forKey: "sharpen"); store.recipe.edgeSharpen = 0; store.recipe.vignette = 0; store.recipe.straightenAngle = 0; store.renderPreview() }, onToggleActive: {
                            let active = store.recipe.edgeSharpen > 0.004 || store.recipe.vignette > 0.004 || abs(store.recipe.straightenAngle) > 0.05
                            toggleSection("sharpen", isActive: active, zeroOut: {
                                store.recipe.edgeSharpen = 0; store.recipe.vignette = 0; store.recipe.straightenAngle = 0
                            }, restore: { r in
                                store.recipe.edgeSharpen = r.edgeSharpen; store.recipe.vignette = r.vignette; store.recipe.straightenAngle = r.straightenAngle
                            })
                        }) {
                            ApplePhotosGraySlider(title: "Sharpen", value: $store.recipe.edgeSharpen, range: 0...2, defaultValue: 0, onInteractive: { store.renderPreview(isInteractive: true) }) { store.renderPreview() }
                            ApplePhotosGraySlider(title: "Vignette", value: $store.recipe.vignette, range: 0...1, defaultValue: 0, onInteractive: { store.renderPreview(isInteractive: true) }) { store.renderPreview() }
                            ApplePhotosGraySlider(title: "Straighten", value: $store.recipe.straightenAngle, range: -30...30, defaultValue: 0, onInteractive: { NotificationCenter.default.post(name: NSNotification.Name("StraightenGridPulse"), object: true); store.renderPreview(isInteractive: true) }) { NotificationCenter.default.post(name: NSNotification.Name("StraightenGridPulse"), object: false); store.renderPreview() }
                            Button(action: { store.autoStraightenHorizon() }) { Label("Auto-Straighten Horizon (Vision)", systemImage: "level") }.controlSize(.mini).tint(.orange)
                        }
                        Divider().opacity(0.3)
            }
        case "denoise":
            let aid = store.selectedAsset?.localIdentifier ?? ""
            let hasAIDenoise = !aid.isEmpty && store.rawForgeOverrides[aid] != nil
            let isDenoiseOn = store.recipe.denoise > 0.004 || store.recipe.waveletLuma > 0.004 || store.recipe.waveletChroma > 0.004 || hasAIDenoise
            VStack(alignment: .leading, spacing: 2) {
                        ApplePhotosSection(title: "Denoise", systemImage: "sparkles", isActive: isDenoiseOn, isExpanded: bindingForPanel("denoise"), onToggleExpand: { togglePanel("denoise") }, onReset: {
                            stashedRecipes.removeValue(forKey: "denoise")
                            store.recipe.denoise = 0; store.recipe.colorDenoise = 0.5; store.recipe.waveletLuma = 0; store.recipe.waveletChroma = 0; store.recipe.aiDenoiseDetail = 0.5
                            if !aid.isEmpty, let oldURL = store.rawForgeOverrides.removeValue(forKey: aid) {
                                try? FileManager.default.removeItem(at: oldURL)
                                store.lastRawKey = ""
                            }
                            store.renderPreview()
                        }, onToggleActive: {
                            toggleSection("denoise", isActive: isDenoiseOn, zeroOut: {
                                store.recipe.denoise = 0; store.recipe.colorDenoise = 0.5; store.recipe.waveletLuma = 0; store.recipe.waveletChroma = 0
                            }, restore: { r in
                                store.recipe.denoise = r.denoise; store.recipe.colorDenoise = r.colorDenoise; store.recipe.waveletLuma = r.waveletLuma; store.recipe.waveletChroma = r.waveletChroma
                            })
                        }) {
                            VStack(alignment: .leading, spacing: 6) {
                                HStack(spacing: 6) {
                                    Label("AI RAW Denoise", systemImage: "cpu")
                                        .font(.system(size: 10.5, weight: .semibold))
                                        .foregroundColor(.orange)
                                    Spacer()
                                    Picker("", selection: $aiDenoiseModel) {
                                        Text("Natural").tag("NAFNet")
                                        Text("Deep AI").tag("SCUNet")
                                    }
                                    .labelsHidden()
                                    .pickerStyle(.segmented)
                                    .frame(width: 118)
                                    .controlSize(.mini)
                                }
                                ApplePhotosGraySlider(title: "AI Luma", value: $aiDenoiseLuma, range: 0.1...1.0, defaultValue: 0.85, onInteractive: {}) {}
                                ApplePhotosGraySlider(title: "AI Chroma", value: $aiDenoiseChroma, range: 0.1...1.0, defaultValue: 1.0, onInteractive: {}) {}
                                ApplePhotosGraySlider(title: "Detail Recovery", value: $store.recipe.aiDenoiseDetail, range: 0...1, defaultValue: 0.5, onInteractive: { store.renderPreview(isInteractive: true) }) { store.renderPreview() }
                                HStack(spacing: 6) {
                                    Button(action: {
                                        store.runRawForgeDenoise(model: aiDenoiseModel, lumi: aiDenoiseLuma, chroma: aiDenoiseChroma)
                                    }) {
                                        HStack(spacing: 4) {
                                            Image(systemName: "sparkles")
                                            Text(hasAIDenoise ? "Re-run AI Denoise" : "Run AI Denoise")
                                        }
                                        .font(.system(size: 11, weight: .semibold))
                                        .frame(maxWidth: .infinity)
                                        .padding(.vertical, 5)
                                        .background(Color.orange.opacity(0.88), in: RoundedRectangle(cornerRadius: 6))
                                        .foregroundColor(.black)
                                    }
                                    .buttonStyle(.plain)
                                    .disabled(store.selectedAsset == nil || store.rawForgeProgress != nil)

                                    if hasAIDenoise {
                                        Button(action: {
                                            if let oldURL = store.rawForgeOverrides.removeValue(forKey: aid) {
                                                try? FileManager.default.removeItem(at: oldURL)
                                            }
                                            store.lastRawKey = ""
                                            store.renderPreview()
                                            store.statusText = "AI Denoise Removed"
                                        }) {
                                            Image(systemName: "trash")
                                                .font(.system(size: 11))
                                                .padding(6)
                                                .background(Color.white.opacity(0.1), in: RoundedRectangle(cornerRadius: 6))
                                        }
                                        .buttonStyle(.plain)
                                        .help("Remove AI Denoise and Use Original RAW")
                                    }
                                }
                                Divider().opacity(0.25).padding(.vertical, 2)
                                ApplePhotosGraySlider(title: "Luminance", value: $store.recipe.denoise, range: 0...1, defaultValue: 0, onInteractive: { store.renderPreview(isInteractive: true) }) { store.renderPreview() }
                                ApplePhotosGraySlider(title: "Color Noise", value: $store.recipe.colorDenoise, range: 0...1, defaultValue: 0.5, onInteractive: { store.renderPreview(isInteractive: true) }) { store.renderPreview() }
                                ApplePhotosGraySlider(title: "Wavelet Luma", value: $store.recipe.waveletLuma, range: 0...1, defaultValue: 0, onInteractive: { store.renderPreview(isInteractive: true) }) { store.renderPreview() }
                                ApplePhotosGraySlider(title: "Wavelet Chroma", value: $store.recipe.waveletChroma, range: 0...1, defaultValue: 0, onInteractive: { store.renderPreview(isInteractive: true) }) { store.renderPreview() }
                            }
                        }
                        Divider().opacity(0.3)
            }
        case "raw":
            VStack(alignment: .leading, spacing: 2) {
                        ApplePhotosSection(title: "RAW & Lens", systemImage: "camera.filters", isActive: abs(store.recipe.rawExposure) > 0.004 || abs(store.recipe.rawBoostAmount - 1.0) > 0.004, isExpanded: bindingForPanel("raw"), onToggleExpand: { togglePanel("raw") }, onReset: { stashedRecipes.removeValue(forKey: "raw"); store.recipe.rawExposure = 0; store.recipe.rawBoostAmount = 1.0; store.renderPreview() }, onToggleActive: {
                            let active = abs(store.recipe.rawExposure) > 0.004 || abs(store.recipe.rawBoostAmount - 1.0) > 0.004
                            toggleSection("raw", isActive: active, zeroOut: {
                                store.recipe.rawExposure = 0; store.recipe.rawBoostAmount = 1.0
                            }, restore: { r in
                                store.recipe.rawExposure = r.rawExposure; store.recipe.rawBoostAmount = r.rawBoostAmount
                            })
                        }) {
                            ApplePhotosGraySlider(title: "RAW Exposure", value: $store.recipe.rawExposure, range: -4...4, defaultValue: 0, onInteractive: { store.renderPreview(isInteractive: true) }) { store.renderPreview() }
                            ApplePhotosGraySlider(title: "Boost", value: $store.recipe.rawBoostAmount, range: 0...1, defaultValue: 1.0, onInteractive: { store.renderPreview(isInteractive: true) }) { store.renderPreview() }
                            ApplePhotosGraySlider(title: "Shadow Boost", value: $store.recipe.rawBoostShadowAmount, range: 0...1, defaultValue: 0.0, onInteractive: { store.renderPreview(isInteractive: true) }) { store.renderPreview() }
                            ApplePhotosGraySlider(title: "Shadow Bias", value: $store.recipe.rawShadowBias, range: -1...1, defaultValue: 0, onInteractive: { store.renderPreview(isInteractive: true) }) { store.renderPreview() }
                            ApplePhotosGraySlider(title: "Local Tone Map", value: $store.recipe.rawLocalToneMapAmount, range: 0...1, defaultValue: 0.0, onInteractive: { store.renderPreview(isInteractive: true) }) { store.renderPreview() }
                            ApplePhotosGraySlider(title: "RAW Contrast", value: $store.recipe.rawContrastAmount, range: 0...1, defaultValue: 0.0, onInteractive: { store.renderPreview(isInteractive: true) }) { store.renderPreview() }
                            ApplePhotosGraySlider(title: "RAW Sharpness", value: $store.recipe.rawSharpnessAmount, range: 0...1, defaultValue: 0.5, onInteractive: { store.renderPreview(isInteractive: true) }) { store.renderPreview() }
                            Toggle("Apple Built-in Lens Profile", isOn: $store.recipe.rawAppleLensCorrection)
                                .font(.system(size: 11)).toggleStyle(.switch).controlSize(.mini)
                                .onChange(of: store.recipe.rawAppleLensCorrection) { _, _ in store.renderPreview() }
                                HStack(spacing: 6) {
                                Button("Denoise Light") { store.runRawForgeDenoise(model: store.recipe.rfModel, lumi: store.recipe.rfLuma, chroma: store.recipe.rfChroma) }.buttonStyle(.borderedProminent).tint(.orange).controlSize(.small)
                            }
                        }
                        Divider().opacity(0.3)
            }
        case "lensfun":
            VStack(alignment: .leading, spacing: 2) {
                        ApplePhotosSection(title: "Optical Geometry", systemImage: "camera.metering.center.weighted", isActive: store.recipe.lensCorrection > 0.004 || store.recipe.manualLens != nil, isExpanded: bindingForPanel("lensfun"), onToggleExpand: { togglePanel("lensfun") }, onReset: {
                            store.recipe.lensCorrection = 0; store.recipe.manualLens = nil; store.renderPreview()
                        }, onAuto: {
                            store.recipe.manualLens = nil; store.recipe.lensCorrection = 1.0; store.recipe.rawAppleLensCorrection = false; store.renderPreview()
                        }, onToggleActive: {
                            let active = store.recipe.lensCorrection > 0.004 || store.recipe.manualLens != nil
                            toggleSection("lensfun", isActive: active, zeroOut: {
                                store.recipe.lensCorrection = 0; store.recipe.manualLens = nil
                            }, restore: { r in
                                store.recipe.lensCorrection = r.lensCorrection > 0.004 ? r.lensCorrection : 1.0; store.recipe.manualLens = r.manualLens
                            })
                        }) {
                            HStack(spacing: 6) {
                                Text(store.recipe.manualLens ?? store.lensProfileText).font(.system(size: 11)).foregroundColor(.white.opacity(0.85)).lineLimit(1)
                                Spacer()
                                Button("Select...") {
                                    if cachedLenses.isEmpty { cachedLenses = LensfunBridge.shared().allLensModels() }
                                    lensSearchText = ""; showLensPicker = true
                                }.controlSize(.mini)
                            }
                            ApplePhotosGraySlider(title: "Correction", value: $store.recipe.lensCorrection, range: 0...1, defaultValue: 0, onInteractive: { store.renderPreview(isInteractive: true) }) { store.renderPreview() }
                        }
            }
        default: EmptyView()
        }
    }

    @ViewBuilder private var proAndAICardsSection: some View {
        SceneReferredAndCropCard(store: store)
        AIAssistantInspectorCard(store: store)
        PrecisionAndColorEditorCard(store: store)
        ThreeWayColorEditorCard(store: store)
        GradientMasksCard(store: store)
        StyleAndFilmLabCard(store: store)
        ProOpticsAndProofingCard(store: store)
        RestoreAIInspectorCard(store: store)
        UserPresetsInspectorCard(store: store)
    }
}


struct SceneReferredAndCropCard: View {
    @ObservedObject var store: LibraryStore
    @State private var isExpanded = true
    @AppStorage("sceneReferredToneWB") private var sceneReferredOn: Bool = true

    private var hasCrop: Bool {
        store.recipe.cropZoom > 1.001 ||
        abs(store.recipe.cropX) > 0.001 ||
        abs(store.recipe.cropY) > 0.001 ||
        abs(store.recipe.cropW - 1.0) > 0.001 ||
        abs(store.recipe.cropH - 1.0) > 0.001
    }

    private var isActive: Bool {
        sceneReferredOn || store.recipe.portraitBokehAmount > 0.004 || hasCrop
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            Divider().opacity(0.3)
            ApplePhotosSection(
                title: "Scene-Referred, Bokeh & Crop",
                systemImage: "crop.rotate",
                isActive: isActive,
                isExpanded: $isExpanded,
                onReset: {
                    sceneReferredOn = false
                    store.recipe.aiDenoiseDetail = 0.5
                    store.recipe.portraitBokehAmount = 0.0
                    store.recipe.cropZoom = 1.0
                    store.recipe.cropX = 0.0; store.recipe.cropY = 0.0
                    store.recipe.cropW = 1.0; store.recipe.cropH = 1.0
                    store.renderPreview()
                }
            ) {
                VStack(alignment: .leading, spacing: 8) {
                    HStack {
                        Label("Scene-Referred Tone Pipeline", systemImage: "cpu")
                            .font(.system(size: 11, weight: .semibold)).foregroundColor(.secondary)
                        Spacer()
                        Toggle("", isOn: $sceneReferredOn)
                            .labelsHidden().toggleStyle(.switch).controlSize(.mini)
                            .onChange(of: sceneReferredOn) { _, newVal in
                                store.renderPreview()
                            }
                    }
                    if sceneReferredOn {
                        ApplePhotosGraySlider(
                            title: "AI Detail Recovery",
                            value: $store.recipe.aiDenoiseDetail,
                            range: 0...1,
                            defaultValue: 0.5,
                            onInteractive: { store.renderPreview(isInteractive: true) }
                        ) { store.renderPreview() }
                    }
                    Divider().opacity(0.25)
                    ApplePhotosGraySlider(
                        title: "Portrait Bokeh",
                        value: $store.recipe.portraitBokehAmount,
                        range: 0...1,
                        defaultValue: 0.0,
                        onInteractive: { store.renderPreview(isInteractive: true) }
                    ) { store.renderPreview() }
                    Divider().opacity(0.25)
                    HStack(spacing: 6) {
                        Button(action: { store.smartAutoCropWithSaliency() }) {
                            Label("AI Auto-Crop", systemImage: "viewfinder")
                        }
                        .buttonStyle(.borderedProminent).tint(.orange).controlSize(.mini)
                        if hasCrop {
                            Button("Reset Crop") {
                                store.recipe.cropZoom = 1.0
                                store.recipe.cropX = 0.0; store.recipe.cropY = 0.0
                                store.recipe.cropW = 1.0; store.recipe.cropH = 1.0
                                store.renderPreview()
                            }
                            .controlSize(.mini)
                        }
                    }
                    ApplePhotosGraySlider(
                        title: "Crop Zoom",
                        value: $store.recipe.cropZoom,
                        range: 1.0...3.0,
                        defaultValue: 1.0,
                        onInteractive: { store.renderPreview(isInteractive: true) }
                    ) { store.renderPreview() }
                }
            }
        }
    }
}

struct ApertureHUDView: View {
    @ObservedObject var store: LibraryStore
    @Binding var isPresented: Bool
    @State private var hudTab: Int = 0
    @State private var offset: CGSize = .zero
    @GestureState private var dragOffset: CGSize = .zero

    var body: some View {
        VStack(spacing: 0) {
            // Classic Aperture HUD smoked-glass title bar (draggable)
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

struct ApertureLoupeOverlay: View {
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

    static func diskURL(_ id: String) -> URL {
        let safe = id.replacingOccurrences(of: "/", with: "_")
        let dir = FileManager.default.urls(for: .cachesDirectory, in: .userDomainMask).first!.appendingPathComponent("ApertureStudio/Thumbs", isDirectory: true)
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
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
                }
            } else if !store.isAnalyzingVisualLookUp {
                Text("Run a lookup to see what the photo shows.").font(.system(size: 10)).foregroundColor(.secondary)
            }
        }
        .padding(8)
        .background(Color(white: 0.19), in: RoundedRectangle(cornerRadius: 6))
    }
}
