import SwiftUI
import Photos
import AppKit

struct LightTableCardState: Identifiable, Codable, Equatable {
    var id: String // PHAsset.localIdentifier
    var x: Double
    var y: Double
    var width: Double
    var rotation: Double
    var zIndex: Double
}

@MainActor
final class LightTableStore: ObservableObject {
    static let shared = LightTableStore()
    @Published var cards: [LightTableCardState] = []
    @Published var selectedCardID: String? = nil
    private let saveURL: URL

    private init() {
        let dir = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask).first!.appendingPathComponent("PhotoCommander", isDirectory: true)
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        self.saveURL = dir.appendingPathComponent("light_table_state.json")
        load()
    }

    func load() {
        guard let data = try? Data(contentsOf: saveURL),
              let decoded = try? JSONDecoder().decode([LightTableCardState].self, from: data) else { return }
        self.cards = decoded
    }

    func save() {
        if let data = try? JSONEncoder().encode(cards) {
            try? data.write(to: saveURL, options: .atomic)
        }
    }

    func seedIfEmpty(with assets: [PHAsset]) {
        guard cards.isEmpty, !assets.isEmpty else { return }
        let subset = Array(assets.prefix(24))
        arrangeSpread(assets: subset, organicTilt: true)
    }

    func addAssets(_ assets: [PHAsset]) {
        let existing = Set(cards.map(\.id))
        var maxZ = cards.map(\.zIndex).max() ?? 0
        var offsetIndex = cards.count
        for a in assets where !existing.contains(a.localIdentifier) {
            maxZ += 1
            let col = offsetIndex % 5
            let row = offsetIndex / 5
            let card = LightTableCardState(
                id: a.localIdentifier,
                x: 180 + Double(col) * 235,
                y: 160 + Double(row) * 195,
                width: 210,
                rotation: Double((offsetIndex % 3) - 1) * 1.8,
                zIndex: maxZ
            )
            cards.append(card)
            offsetIndex += 1
        }
        save()
    }

    func bringToFront(_ id: String) {
        selectedCardID = id
        guard let idx = cards.firstIndex(where: { $0.id == id }) else { return }
        let maxZ = cards.map(\.zIndex).max() ?? 0
        if cards[idx].zIndex < maxZ {
            cards[idx].zIndex = maxZ + 1
            save()
        }
    }

    func removeCard(_ id: String) {
        cards.removeAll { $0.id == id }
        if selectedCardID == id { selectedCardID = nil }
        save()
    }

    func clearAll() {
        cards.removeAll()
        selectedCardID = nil
        save()
    }

    func arrangeSpread(assets: [PHAsset]? = nil, organicTilt: Bool = false) {
        let ids = assets?.map(\.localIdentifier) ?? cards.map(\.id)
        var next: [LightTableCardState] = []
        for (i, id) in ids.enumerated() {
            let col = i % 5
            let row = i / 5
            let tilt = organicTilt ? Double((i % 3) - 1) * 2.0 : 0.0
            next.append(LightTableCardState(
                id: id,
                x: 170 + Double(col) * 240,
                y: 155 + Double(row) * 195,
                width: 215,
                rotation: tilt,
                zIndex: Double(i + 1)
            ))
        }
        cards = next
        save()
    }

    func arrangeHeroAndSupporting() {
        guard !cards.isEmpty else { return }
        var ordered = cards
        if let sel = selectedCardID, let sIdx = ordered.firstIndex(where: { $0.id == sel }) {
            let hero = ordered.remove(at: sIdx)
            ordered.insert(hero, at: 0)
        }
        var next: [LightTableCardState] = []
        for (i, c) in ordered.enumerated() {
            if i == 0 {
                next.append(LightTableCardState(id: c.id, x: 260, y: 290, width: 420, rotation: 0, zIndex: 100))
            } else {
                let sub = i - 1
                let col = sub % 3
                let row = sub / 3
                next.append(LightTableCardState(
                    id: c.id,
                    x: 590 + Double(col) * 205,
                    y: 150 + Double(row) * 170,
                    width: 185,
                    rotation: 0,
                    zIndex: Double(i)
                ))
            }
        }
        cards = next
        save()
    }

    func arrangeClusterPile() {
        guard !cards.isEmpty else { return }
        let angles: [Double] = [-6, 4, -3, 7, -5, 2, -2, 5]
        for i in cards.indices {
            cards[i].x = 520 + Double((i % 5) - 2) * 28
            cards[i].y = 320 + Double((i % 4) - 1) * 22
            cards[i].width = 270
            cards[i].rotation = angles[i % angles.count]
            cards[i].zIndex = Double(i + 1)
        }
        save()
    }

    func spatialSortedIDs() -> [String] {
        cards.sorted { a, b in
            let rowA = Int(a.y / 140.0)
            let rowB = Int(b.y / 140.0)
            if rowA != rowB { return rowA < rowB }
            return a.x < b.x
        }.map(\.id)
    }
}

struct PhotoCommanderLightTableView: View {
    @ObservedObject var store: LibraryStore
    let availableAssets: [PHAsset]
    var onEditAsset: (PHAsset) -> Void
    var onPlaySlideshow: ([PHAsset]) -> Void
    var onClose: () -> Void

    @StateObject private var lt = LightTableStore.shared
    @State private var canvasZoom: CGFloat = 1.0
    @State private var canvasOffset: CGSize = .zero
    @State private var panDragStart: CGSize? = nil
    @State private var showDotGrid: Bool = true
    @State private var snapToGrid: Bool = false
    @State private var showTray: Bool = true
    @State private var resolvedAssets: [String: PHAsset] = [:]

    var body: some View {
        VStack(spacing: 0) {
            lightTableToolbar
            ZStack {
                Color(red: 0.10, green: 0.11, blue: 0.12).ignoresSafeArea()
                if showDotGrid {
                    LightTableDotGrid(spacing: 28 * canvasZoom, offset: canvasOffset).allowsHitTesting(false)
                }
                ZStack(alignment: .topLeading) {
                    Color.clear.contentShape(Rectangle())
                        .gesture(
                            DragGesture()
                                .onChanged { val in
                                    if panDragStart == nil { panDragStart = canvasOffset }
                                    let base = panDragStart ?? .zero
                                    canvasOffset = CGSize(width: base.width + val.translation.width, height: base.height + val.translation.height)
                                }
                                .onEnded { _ in panDragStart = nil }
                        )
                    ForEach($lt.cards) { $card in
                        if let asset = resolvedAssets[card.id] {
                            LightTableCardView(
                                store: store, asset: asset, card: $card,
                                isSelected: lt.selectedCardID == card.id,
                                canvasZoom: canvasZoom, snapToGrid: snapToGrid,
                                onSelect: { lt.bringToFront(card.id); store.selectAsset(asset); store.selectedAssetIDs = [asset.localIdentifier] },
                                onDoubleClick: { onEditAsset(asset) },
                                onRemove: { lt.removeCard(card.id) },
                                onCommit: { lt.save() }
                            )
                            .zIndex(card.zIndex)
                        }
                    }
                }
                .scaleEffect(canvasZoom, anchor: .topLeading)
                .offset(canvasOffset)
                .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
                .clipped()

                if lt.cards.isEmpty {
                    VStack(spacing: 12) {
                        Image(systemName: "rectangle.3.offgrid").font(.system(size: 38, weight: .light)).foregroundColor(.white.opacity(0.45))
                        Text("Light Table er tomt").font(.system(size: 16, weight: .semibold)).foregroundColor(.white.opacity(0.85))
                        Button("Add up to 20 photos from view") {
                            lt.addAssets(Array(availableAssets.prefix(20)))
                            refreshResolvedAssets()
                        }.buttonStyle(.borderedProminent).tint(.orange)
                    }
                    .padding(28).background(Color.black.opacity(0.55), in: RoundedRectangle(cornerRadius: 14))
                }
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            if showTray { photoTrayStrip }
        }
        .onAppear {
            let chosen = (!store.isAllSelected && store.selectedAssetIDs.count > 1)
                ? availableAssets.filter { store.selectedAssetIDs.contains($0.localIdentifier) }
                : availableAssets
            lt.seedIfEmpty(with: chosen)
            refreshResolvedAssets()
        }
    }

    private var lightTableToolbar: some View {
        HStack(spacing: 10) {
            Button(action: onClose) {
                Label("Close Light Table", systemImage: "xmark").font(.system(size: 12, weight: .semibold))
            }.buttonStyle(.bordered).controlSize(.small)

            Divider().frame(height: 16)

            Menu {
                Button("Spread Out (Clean Grid)") { withAnimation(.spring(response: 0.35)) { lt.arrangeSpread(organicTilt: false) } }
                Button("Spred ud (Let vinkel)") { withAnimation(.spring(response: 0.35)) { lt.arrangeSpread(organicTilt: true) } }
                Button("Hero + Supporting Photos") { withAnimation(.spring(response: 0.35)) { lt.arrangeHeroAndSupporting() } }
                Button("Saml i bunke (Pile)") { withAnimation(.spring(response: 0.35)) { lt.arrangeClusterPile() } }
                Divider()
                Button("Ryd bordet", role: .destructive) { withAnimation { lt.clearAll() } }
            } label: {
                Label("Arranger", systemImage: "square.grid.3x2").font(.system(size: 12, weight: .medium))
            }.menuStyle(.borderlessButton).fixedSize()

            Button(action: {
                let toAdd = (!store.isAllSelected && !store.selectedAssetIDs.isEmpty)
                    ? availableAssets.filter { store.selectedAssetIDs.contains($0.localIdentifier) }
                    : Array(availableAssets.prefix(12))
                withAnimation(.spring(response: 0.3)) { lt.addAssets(toAdd) }
                refreshResolvedAssets()
            }) {
                Label("Add Photos", systemImage: "plus.rectangle.on.rectangle").font(.system(size: 12, weight: .medium))
            }.buttonStyle(.bordered).controlSize(.small)

            Toggle(isOn: $snapToGrid) { Label("Snap", systemImage: "grid").font(.system(size: 11)) }.toggleStyle(.button).controlSize(.small)
            Toggle(isOn: $showDotGrid) { Image(systemName: "circle.grid.3x3") }.toggleStyle(.button).controlSize(.small)

            Spacer()

            HStack(spacing: 6) {
                Image(systemName: "minus.magnifyingglass").font(.system(size: 11)).foregroundColor(.secondary)
                Slider(value: $canvasZoom, in: 0.35...2.0).frame(width: 95)
                Image(systemName: "plus.magnifyingglass").font(.system(size: 11)).foregroundColor(.secondary)
                Text("\(Int(canvasZoom * 100))%").font(.system(size: 11, design: .monospaced)).foregroundColor(.secondary).frame(width: 38)
                Button("100%") { withAnimation(.spring(response: 0.25)) { canvasZoom = 1.0; canvasOffset = .zero } }.controlSize(.mini)
            }

            Divider().frame(height: 16)

            Button(action: {
                let orderedAssets = lt.spatialSortedIDs().compactMap { resolvedAssets[$0] }
                if !orderedAssets.isEmpty { onPlaySlideshow(orderedAssets) }
            }) {
                Label("Slideshow from Table", systemImage: "play.fill").font(.system(size: 12, weight: .semibold))
            }.buttonStyle(.borderedProminent).tint(.orange).controlSize(.small).disabled(lt.cards.isEmpty)

            Button(action: { withAnimation { showTray.toggle() } }) { Image(systemName: showTray ? "tray.fill" : "tray") }.controlSize(.small)
        }
        .padding(.horizontal, 14).padding(.vertical, 8)
        .background(Color(red: 0.15, green: 0.16, blue: 0.18))
        .overlay(Rectangle().fill(Color.black.opacity(0.6)).frame(height: 1), alignment: .bottom)
    }

    private var photoTrayStrip: some View {
        let onTable = Set(lt.cards.map(\.id))
        return VStack(spacing: 0) {
            Rectangle().fill(Color.white.opacity(0.1)).frame(height: 1)
            ScrollView(.horizontal, showsIndicators: false) {
                HStack(spacing: 8) {
                    ForEach(availableAssets.prefix(80), id: \.localIdentifier) { asset in
                        let placed = onTable.contains(asset.localIdentifier)
                        LightTableTrayThumb(asset: asset, isPlaced: placed)
                            .onTapGesture {
                                if placed { lt.bringToFront(asset.localIdentifier) }
                                else { withAnimation(.spring(response: 0.3)) { lt.addAssets([asset]) }; refreshResolvedAssets() }
                            }
                    }
                }
                .padding(.horizontal, 12).padding(.vertical, 8)
            }
            .frame(height: 76)
            .background(Color(red: 0.13, green: 0.14, blue: 0.16))
        }
    }

    private func refreshResolvedAssets() {
        var map: [String: PHAsset] = [:]
        for a in availableAssets { map[a.localIdentifier] = a }
        for a in store.assets { map[a.localIdentifier] = a }
        let missing = lt.cards.map(\.id).filter { map[$0] == nil }
        if !missing.isEmpty {
            let res = PHAsset.fetchAssets(withLocalIdentifiers: missing, options: nil)
            res.enumerateObjects { asset, _, _ in map[asset.localIdentifier] = asset }
        }
        resolvedAssets = map
    }
}

private struct LightTableCardView: View {
    @ObservedObject var store: LibraryStore
    let asset: PHAsset
    @Binding var card: LightTableCardState
    let isSelected: Bool
    let canvasZoom: CGFloat
    let snapToGrid: Bool
    var onSelect: () -> Void
    var onDoubleClick: () -> Void
    var onRemove: () -> Void
    var onCommit: () -> Void

    @State private var thumb: NSImage? = nil
    @State private var reqID: PHImageRequestID = PHInvalidImageRequestID
    @State private var dragStartPos: CGPoint? = nil
    @State private var resizeStartWidth: Double? = nil

    var body: some View {
        let aspect = asset.pixelHeight > 0 ? CGFloat(asset.pixelWidth) / CGFloat(asset.pixelHeight) : 1.4
        let cardW = CGFloat(card.width)
        let cardH = max(70, cardW / max(0.45, min(2.4, aspect)))

        VStack(spacing: 4) {
            ZStack(alignment: .topTrailing) {
                if let thumb = thumb {
                    Image(nsImage: thumb)
                        .resizable()
                        .scaledToFill()
                        .frame(width: cardW, height: cardH)
                        .clipped()
                } else {
                    Color.white.opacity(0.08)
                        .frame(width: cardW, height: cardH)
                }

                if isSelected {
                    HStack(spacing: 4) {
                        Button(action: { card.rotation -= 3; onCommit() }) {
                            Image(systemName: "rotate.left").font(.system(size: 10, weight: .bold))
                        }.buttonStyle(.plain)
                        Button(action: { card.rotation = 0; onCommit() }) {
                            Text("0°").font(.system(size: 9, weight: .bold))
                        }.buttonStyle(.plain)
                        Button(action: { card.rotation += 3; onCommit() }) {
                            Image(systemName: "rotate.right").font(.system(size: 10, weight: .bold))
                        }.buttonStyle(.plain)
                        Button(action: onRemove) {
                            Image(systemName: "xmark").font(.system(size: 10, weight: .bold)).foregroundColor(.orange)
                        }.buttonStyle(.plain)
                    }
                    .foregroundColor(.white)
                    .padding(.horizontal, 7).padding(.vertical, 4)
                    .background(Color.black.opacity(0.75), in: Capsule())
                    .padding(6)
                }
            }

            HStack(spacing: 4) {
                Text(store.customDisplayName(for: asset))
                    .font(.system(size: 10, weight: .medium))
                    .foregroundColor(.white.opacity(0.85))
                    .lineLimit(1)
                Spacer()
                if asset.isFavorite {
                    Image(systemName: "heart.fill").font(.system(size: 9)).foregroundColor(.pink)
                }
            }
            .frame(width: cardW)
        }
        .padding(6)
        .background(Color(red: 0.17, green: 0.18, blue: 0.20))
        .cornerRadius(6)
        .overlay(
            RoundedRectangle(cornerRadius: 6)
                .stroke(isSelected ? Color.orange : Color.white.opacity(0.18), lineWidth: isSelected ? 2 : 0.8)
        )
        .overlay(alignment: .bottomTrailing) {
            if isSelected {
                Circle()
                    .fill(Color.orange)
                    .frame(width: 14, height: 14)
                    .overlay(Image(systemName: "arrow.up.left.and.arrow.down.right").font(.system(size: 7, weight: .bold)).foregroundColor(.black))
                    .offset(x: 5, y: 5)
                    .gesture(
                        DragGesture()
                            .onChanged { val in
                                if resizeStartWidth == nil { resizeStartWidth = card.width }
                                let delta = Double(val.translation.width / max(0.3, canvasZoom))
                                card.width = max(110, min(680, (resizeStartWidth ?? card.width) + delta))
                            }
                            .onEnded { _ in resizeStartWidth = nil; onCommit() }
                    )
            }
        }
        .shadow(color: .black.opacity(isSelected ? 0.85 : 0.55), radius: isSelected ? 20 : 10, y: 6)
        .rotationEffect(.degrees(card.rotation))
        .position(x: card.x, y: card.y)
        .onTapGesture(count: 2) { onDoubleClick() }
        .onTapGesture(count: 1) { onSelect() }
        .gesture(
            DragGesture()
                .onChanged { val in
                    if dragStartPos == nil {
                        onSelect()
                        dragStartPos = CGPoint(x: card.x, y: card.y)
                    }
                    let start = dragStartPos ?? CGPoint(x: card.x, y: card.y)
                    var nx = start.x + Double(val.translation.width / max(0.3, canvasZoom))
                    var ny = start.y + Double(val.translation.height / max(0.3, canvasZoom))
                    if snapToGrid {
                        nx = (nx / 28.0).rounded() * 28.0
                        ny = (ny / 28.0).rounded() * 28.0
                    }
                    card.x = max(60, nx)
                    card.y = max(60, ny)
                }
                .onEnded { _ in dragStartPos = nil; onCommit() }
        )
        .onAppear {
            let opts = PHImageRequestOptions()
            opts.deliveryMode = .highQualityFormat
            opts.resizeMode = .fast
            reqID = PHImageManager.default().requestImage(for: asset, targetSize: CGSize(width: 720, height: 720), contentMode: .aspectFit, options: opts) { img, _ in
                if let img = img { self.thumb = img }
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

private struct LightTableTrayThumb: View {
    let asset: PHAsset
    let isPlaced: Bool
    @State private var thumb: NSImage? = nil
    @State private var reqID: PHImageRequestID = PHInvalidImageRequestID

    var body: some View {
        ZStack(alignment: .topTrailing) {
            if let thumb = thumb {
                Image(nsImage: thumb).resizable().scaledToFill().frame(width: 68, height: 54).clipped()
            } else {
                Color.white.opacity(0.08).frame(width: 68, height: 54)
            }
            if isPlaced {
                Image(systemName: "checkmark.circle.fill")
                    .font(.system(size: 11))
                    .foregroundColor(.orange)
                    .background(Color.black.opacity(0.6), in: Circle())
                    .padding(3)
            }
        }
        .cornerRadius(5)
        .overlay(RoundedRectangle(cornerRadius: 5).stroke(isPlaced ? Color.orange.opacity(0.7) : Color.white.opacity(0.18), lineWidth: 1))
        .opacity(isPlaced ? 0.72 : 1.0)
        .onAppear {
            let opts = PHImageRequestOptions()
            opts.deliveryMode = .opportunistic
            opts.resizeMode = .fast
            reqID = PHImageManager.default().requestImage(for: asset, targetSize: CGSize(width: 140, height: 110), contentMode: .aspectFill, options: opts) { img, _ in
                if let img = img { self.thumb = img }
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

private struct LightTableDotGrid: View {
    let spacing: CGFloat
    let offset: CGSize

    var body: some View {
        Canvas { ctx, size in
            let step = max(14, spacing)
            let startX = offset.width.truncatingRemainder(dividingBy: step)
            let startY = offset.height.truncatingRemainder(dividingBy: step)
            var x = startX
            while x < size.width {
                var y = startY
                while y < size.height {
                    ctx.fill(Path(ellipseIn: CGRect(x: x - 1, y: y - 1, width: 2, height: 2)), with: .color(.white.opacity(0.11)))
                    y += step
                }
                x += step
            }
        }
    }
}
