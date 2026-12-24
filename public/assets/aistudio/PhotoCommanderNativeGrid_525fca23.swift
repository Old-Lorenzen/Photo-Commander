import SwiftUI
import AppKit
import Photos
import ImageIO
import UniformTypeIdentifiers

@MainActor
final class PhotoGridCellItem: NSCollectionViewItem {
    static let reuseID = NSUserInterfaceItemIdentifier("PhotoGridCellItem")

    private let cardView = NSView()
    private let thumbView = NSImageView()
    private let badgeStack = NSStackView()
    private let ratingLabel = NSTextField(labelWithString: "")
    private let heartView = NSImageView()
    private let rejectView = NSImageView()
    private let checkView = NSImageView()
    private let stackPill = NSTextField(labelWithString: "")
    private let videoPill = NSTextField(labelWithString: "")

    private var currentAssetID: String = ""
    private var requestID: PHImageRequestID = PHInvalidImageRequestID
    private var isLoadingDisk: Bool = false
    private var refreshObserver: NSObjectProtocol?

    override func loadView() {
        let root = NSView(frame: NSRect(x: 0, y: 0, width: 150, height: 150))
        root.wantsLayer = true

        cardView.wantsLayer = true
        cardView.layer?.cornerRadius = 8
        cardView.layer?.borderWidth = 0.8
        cardView.layer?.borderColor = NSColor.white.withAlphaComponent(0.08).cgColor
        cardView.layer?.backgroundColor = NSColor.white.withAlphaComponent(0.025).cgColor
        cardView.translatesAutoresizingMaskIntoConstraints = false
        root.addSubview(cardView)

        thumbView.imageScaling = .scaleProportionallyUpOrDown
        thumbView.imageAlignment = .alignCenter
        thumbView.wantsLayer = true
        thumbView.layer?.cornerRadius = 5
        thumbView.layer?.masksToBounds = true
        thumbView.translatesAutoresizingMaskIntoConstraints = false
        cardView.addSubview(thumbView)

        badgeStack.orientation = .horizontal
        badgeStack.spacing = 4
        badgeStack.alignment = .centerY
        badgeStack.translatesAutoresizingMaskIntoConstraints = false
        cardView.addSubview(badgeStack)

        for (lbl, bg, fg) in [(stackPill, NSColor.systemOrange, NSColor.black), (ratingLabel, NSColor.black.withAlphaComponent(0.68), NSColor.systemOrange), (videoPill, NSColor.black.withAlphaComponent(0.68), NSColor.white)] {
            lbl.font = .monospacedDigitSystemFont(ofSize: 9.5, weight: .bold)
            lbl.textColor = fg
            lbl.wantsLayer = true
            lbl.layer?.backgroundColor = bg.cgColor
            lbl.layer?.cornerRadius = 4
            lbl.isHidden = true
        }
        ratingLabel.translatesAutoresizingMaskIntoConstraints = false
        videoPill.translatesAutoresizingMaskIntoConstraints = false
        cardView.addSubview(ratingLabel)
        cardView.addSubview(videoPill)

        for (iv, sym, tint) in [(heartView, "heart.fill", NSColor.systemRed), (rejectView, "xmark.circle.fill", NSColor.systemRed), (checkView, "checkmark.circle.fill", NSColor.controlAccentColor)] {
            iv.image = NSImage(systemSymbolName: sym, accessibilityDescription: nil)
            iv.contentTintColor = tint
            iv.isHidden = true
        }
        [stackPill, heartView, rejectView, checkView].forEach { badgeStack.addArrangedSubview($0) }

        NSLayoutConstraint.activate([
            cardView.topAnchor.constraint(equalTo: root.topAnchor), cardView.leadingAnchor.constraint(equalTo: root.leadingAnchor),
            cardView.trailingAnchor.constraint(equalTo: root.trailingAnchor), cardView.bottomAnchor.constraint(equalTo: root.bottomAnchor),
            thumbView.topAnchor.constraint(equalTo: cardView.topAnchor, constant: 6), thumbView.leadingAnchor.constraint(equalTo: cardView.leadingAnchor, constant: 6),
            thumbView.trailingAnchor.constraint(equalTo: cardView.trailingAnchor, constant: -6), thumbView.bottomAnchor.constraint(equalTo: cardView.bottomAnchor, constant: -6),
            badgeStack.topAnchor.constraint(equalTo: cardView.topAnchor, constant: 7), badgeStack.trailingAnchor.constraint(equalTo: cardView.trailingAnchor, constant: -7),
            ratingLabel.bottomAnchor.constraint(equalTo: cardView.bottomAnchor, constant: -7), ratingLabel.leadingAnchor.constraint(equalTo: cardView.leadingAnchor, constant: 7),
            videoPill.bottomAnchor.constraint(equalTo: cardView.bottomAnchor, constant: -7), videoPill.trailingAnchor.constraint(equalTo: cardView.trailingAnchor, constant: -7)
        ])
        self.view = root
        refreshObserver = NotificationCenter.default.addObserver(forName: NSNotification.Name("RefreshAssetThumb"), object: nil, queue: .main) { [weak self] note in
            guard let self, let id = note.object as? String, id == self.currentAssetID else { return }
            if let edited = LibraryStore.shared?.editedThumbnails[id] ?? GridThumbCache.shared.object(forKey: id as NSString) { self.thumbView.image = edited }
        }
    }
    deinit { if let obs = refreshObserver { NotificationCenter.default.removeObserver(obs) } }

    override func prepareForReuse() {
        super.prepareForReuse()
        if requestID != PHInvalidImageRequestID { PHImageManager.default().cancelImageRequest(requestID); requestID = PHInvalidImageRequestID }
        thumbView.image = nil; currentAssetID = ""; isLoadingDisk = false
    }

    func configure(asset: PHAsset, store: LibraryStore, isSelected: Bool, showMultiCheck: Bool) {
        let id = asset.localIdentifier
        let sameAsset = (currentAssetID == id)
        if !sameAsset {
            if requestID != PHInvalidImageRequestID { PHImageManager.default().cancelImageRequest(requestID); requestID = PHInvalidImageRequestID }
            thumbView.image = nil
            currentAssetID = id
            isLoadingDisk = false
        }
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        cardView.layer?.borderWidth = isSelected ? 2.5 : 0.8
        cardView.layer?.borderColor = (isSelected ? NSColor.controlAccentColor : NSColor.white.withAlphaComponent(0.08)).cgColor
        cardView.layer?.backgroundColor = (isSelected ? NSColor.controlAccentColor.withAlphaComponent(0.16) : NSColor.white.withAlphaComponent(0.025)).cgColor
        CATransaction.commit()
        checkView.isHidden = !showMultiCheck

        if let cnt = store.stackForAsset(id)?.memberIDs.count, cnt > 1 { stackPill.stringValue = " \(cnt) "; stackPill.isHidden = false } else { stackPill.isHidden = true }
        heartView.isHidden = !store.isAssetFavorite(asset)
        let isCur = (store.selectedAsset?.localIdentifier == id)
        let isRej = isCur ? store.recipe.isRejected : store.rejectedIDsCache.contains(id)
        rejectView.isHidden = !isRej
        let stars = isCur ? store.recipe.rating : (store.assetRatingsCache[id] ?? 0)
        if stars > 0 && !isRej { ratingLabel.stringValue = " " + String(repeating: "★", count: stars) + " "; ratingLabel.isHidden = false } else { ratingLabel.isHidden = true }
        if asset.mediaType == .video { let s = Int(asset.duration); videoPill.stringValue = String(format: " %d:%02d ", s / 60, s % 60); videoPill.isHidden = false } else { videoPill.isHidden = true }

        if let edited = store.editedThumbnails[id] { if thumbView.image !== edited { thumbView.image = edited }; return }
        if let cached = GridThumbCache.shared.object(forKey: id as NSString) { if thumbView.image !== cached { thumbView.image = cached }; return }
        if sameAsset && (thumbView.image != nil || requestID != PHInvalidImageRequestID || isLoadingDisk) { return }
        isLoadingDisk = true

        let dURL = GridThumbCache.diskURL(id)
        DispatchQueue.global(qos: .userInitiated).async { [weak self] in
            if let diskImg = NSImage(contentsOf: dURL), max(diskImg.size.width, diskImg.size.height) >= GridThumbCache.minPixels {
                GridThumbCache.shared.setObject(diskImg, forKey: id as NSString)
                DispatchQueue.main.async { guard let self, self.currentAssetID == id else { return }; self.thumbView.image = diskImg }
                return
            }
            DispatchQueue.main.async { [weak self] in
                guard let self, self.currentAssetID == id else { return }
                let opts = PHImageRequestOptions(); opts.deliveryMode = .opportunistic; opts.resizeMode = .fast; opts.isNetworkAccessAllowed = true
                let px = GridThumbCache.requestPixels
                self.requestID = PHImageManager.default().requestImage(for: asset, targetSize: CGSize(width: px, height: px), contentMode: .aspectFit, options: opts) { [weak self] im, info in
                    guard let self, let im, self.currentAssetID == id else { return }
                    if (info?[PHImageResultIsDegradedKey] as? Bool) ?? false { if self.thumbView.image == nil { self.thumbView.image = im }; return }
                    self.isLoadingDisk = false
                    GridThumbCache.shared.setObject(im, forKey: id as NSString); self.thumbView.image = im
                    if !GridThumbCache.hasValidFile(dURL) {
                        DispatchQueue.global(qos: .utility).async {
                            if let cg = im.cgImage(forProposedRect: nil, context: nil, hints: nil),
                               let dest = CGImageDestinationCreateWithURL(dURL as CFURL, UTType.jpeg.identifier as CFString, 1, nil) {
                                CGImageDestinationAddImage(dest, cg, [kCGImageDestinationLossyCompressionQuality: 0.86] as CFDictionary)
                                CGImageDestinationFinalize(dest)
                            }
                        }
                    }
                }
            }
        }
    }
}

final class InteractivePhotoCollectionView: NSCollectionView {
    var onDoubleClickAsset: ((PHAsset) -> Void)?
    var onClickAsset: ((PHAsset, NSEvent.ModifierFlags) -> Void)?
    var assetAtIndexPath: ((IndexPath) -> PHAsset?)?

    override func mouseDown(with event: NSEvent) {
        let pt = convert(event.locationInWindow, from: nil)
        if let ip = indexPathForItem(at: pt), let asset = assetAtIndexPath?(ip) {
            if event.clickCount >= 2 { onDoubleClickAsset?(asset) } else { onClickAsset?(asset, event.modifierFlags) }
            window?.makeFirstResponder(self)
            return
        }
        super.mouseDown(with: event)
    }
}

struct NativePhotoGridView: NSViewRepresentable {
    let assets: [PHAsset]
    @ObservedObject var store: LibraryStore
    let thumbSize: Double
    let isEditing: Bool
    let onOpenEdit: (PHAsset) -> Void

    func makeCoordinator() -> Coordinator { Coordinator(parent: self) }

    func makeNSView(context: Context) -> NSScrollView {
        let scroll = NSScrollView(); scroll.hasVerticalScroller = true; scroll.drawsBackground = false
        scroll.automaticallyAdjustsContentInsets = false; scroll.contentInsets = NSEdgeInsets(top: 16, left: 16, bottom: 16, right: 16)
        let layout = NSCollectionViewFlowLayout(); layout.minimumInteritemSpacing = 14; layout.minimumLineSpacing = 14; layout.itemSize = NSSize(width: thumbSize, height: thumbSize)
        let cv = InteractivePhotoCollectionView(); cv.collectionViewLayout = layout; cv.backgroundColors = [.clear]; cv.isSelectable = true; cv.allowsMultipleSelection = true
        cv.register(PhotoGridCellItem.self, forItemWithIdentifier: PhotoGridCellItem.reuseID)
        cv.dataSource = context.coordinator; cv.delegate = context.coordinator; cv.prefetchDataSource = context.coordinator
        cv.assetAtIndexPath = { [weak c = context.coordinator] ip in (c != nil && ip.item >= 0 && ip.item < c!.assets.count) ? c!.assets[ip.item] : nil }
        cv.onClickAsset = { [weak c = context.coordinator] a, f in c?.handleSingleClick(asset: a, flags: f) }
        cv.onDoubleClickAsset = { [weak c = context.coordinator] a in c?.handleDoubleClick(asset: a) }
        scroll.documentView = cv; context.coordinator.collectionView = cv
        return scroll
    }

    func updateNSView(_ scroll: NSScrollView, context: Context) {
        let coord = context.coordinator; coord.parent = self; guard let cv = coord.collectionView else { return }
        if let layout = cv.collectionViewLayout as? NSCollectionViewFlowLayout {
            let newSz = NSSize(width: thumbSize, height: thumbSize)
            if layout.itemSize != newSz { layout.itemSize = newSz; layout.invalidateLayout() }
        }
        let oldIDs = coord.assetIDs
        var idsChanged = (coord.assets.count != assets.count)
        if !idsChanged {
            for i in assets.indices where assets[i].localIdentifier != oldIDs[i] {
                idsChanged = true
                break
            }
        }
        coord.assets = assets
        if idsChanged {
            coord.assetIDs = assets.map(\.localIdentifier)
            let savedOrigin = scroll.contentView.bounds.origin
            let currentTarget = store.selectedAsset?.localIdentifier ?? store.selectedAssetIDs.first
            cv.reloadData()
            if !oldIDs.isEmpty {
                coord.lastScrolledTargetID = currentTarget
                DispatchQueue.main.async {
                    cv.layoutSubtreeIfNeeded()
                    let maxY = max(0, cv.bounds.height - scroll.contentView.bounds.height)
                    let clamped = NSPoint(x: savedOrigin.x, y: min(maxY, max(0, savedOrigin.y)))
                    scroll.contentView.scroll(to: clamped)
                    scroll.reflectScrolledClipView(scroll.contentView)
                }
            } else {
                coord.lastScrolledTargetID = nil
            }
        } else {
            let multi = store.effectiveSelectedCount > 1
            for ip in cv.indexPathsForVisibleItems() where ip.item < assets.count {
                if let item = cv.item(at: ip) as? PhotoGridCellItem {
                    let a = assets[ip.item]; let isSel = store.isAllSelected || store.selectedAssetIDs.contains(a.localIdentifier)
                    item.configure(asset: a, store: store, isSelected: isSel, showMultiCheck: isSel && multi)
                }
            }
        }
        let targetID = store.selectedAsset?.localIdentifier ?? store.selectedAssetIDs.first
        if !store.isAllSelected && store.selectedAssetIDs.count <= 1, let targetID, targetID != coord.lastScrolledTargetID {
            coord.lastScrolledTargetID = targetID
        }
    }

    @MainActor
    final class Coordinator: NSObject, NSCollectionViewDataSource, NSCollectionViewDelegateFlowLayout, NSCollectionViewPrefetching {
        var parent: NativePhotoGridView; weak var collectionView: InteractivePhotoCollectionView?
        var assets: [PHAsset] = []; var assetIDs: [String] = []; var lastScrolledTargetID: String?
        private let prefetcher = PHCachingImageManager()
        init(parent: NativePhotoGridView) { self.parent = parent }
        func collectionView(_ collectionView: NSCollectionView, numberOfItemsInSection section: Int) -> Int { assets.count }
        func collectionView(_ collectionView: NSCollectionView, itemForRepresentedObjectAt indexPath: IndexPath) -> NSCollectionViewItem {
            let item = collectionView.makeItem(withIdentifier: PhotoGridCellItem.reuseID, for: indexPath) as! PhotoGridCellItem
            guard indexPath.item < assets.count else { return item }
            let a = assets[indexPath.item]; let st = parent.store; let isSel = st.isAllSelected || st.selectedAssetIDs.contains(a.localIdentifier)
            item.configure(asset: a, store: st, isSelected: isSel, showMultiCheck: isSel && st.effectiveSelectedCount > 1)
            return item
        }
        func collectionView(_ collectionView: NSCollectionView, prefetchItemsAt indexPaths: [IndexPath]) {
            let warm = indexPaths.compactMap { ($0.item >= 0 && $0.item < assets.count && GridThumbCache.shared.object(forKey: assets[$0.item].localIdentifier as NSString) == nil) ? assets[$0.item] : nil }
            guard !warm.isEmpty else { return }
            let opts = PHImageRequestOptions(); opts.deliveryMode = .highQualityFormat; opts.resizeMode = .fast; opts.isNetworkAccessAllowed = true
            let px = GridThumbCache.requestPixels; prefetcher.startCachingImages(for: warm, targetSize: CGSize(width: px, height: px), contentMode: .aspectFit, options: opts)
        }
        func collectionView(_ collectionView: NSCollectionView, cancelPrefetchingForItemsAt indexPaths: [IndexPath]) {
            let stop = indexPaths.compactMap { ($0.item >= 0 && $0.item < assets.count) ? assets[$0.item] : nil }
            let px = GridThumbCache.requestPixels; if !stop.isEmpty { prefetcher.stopCachingImages(for: stop, targetSize: CGSize(width: px, height: px), contentMode: .aspectFit, options: nil) }
        }
        func handleSingleClick(asset: PHAsset, flags: NSEvent.ModifierFlags) {
            guard !parent.isEditing else { return }
            let store = parent.store; let id = asset.localIdentifier; lastScrolledTargetID = id
            if flags.contains(.command) {
                var nextIDs = store.isAllSelected ? Set(assetIDs) : store.selectedAssetIDs; if store.isAllSelected { store.isAllSelected = false }
                if nextIDs.contains(id) { nextIDs.remove(id); store.selectedAssetIDs = nextIDs; if store.selectedAsset?.localIdentifier == id { store.selectedAsset = assets.first(where: { nextIDs.contains($0.localIdentifier) }) } }
                else { nextIDs.insert(id); store.selectedAssetIDs = nextIDs; store.selectAssetFromGrid(asset, isEditing: parent.isEditing) }
            } else if flags.contains(.shift), let anchorID = store.selectedAsset?.localIdentifier, let idxA = assetIDs.firstIndex(of: anchorID), let idxB = assetIDs.firstIndex(of: id) {
                if store.isAllSelected { store.isAllSelected = false }; store.selectedAssetIDs.formUnion(assetIDs[min(idxA, idxB)...max(idxA, idxB)]); store.selectAssetFromGrid(asset, isEditing: parent.isEditing)
            } else {
                if store.isAllSelected { store.isAllSelected = false }; if store.selectedAssetIDs != [id] { store.selectedAssetIDs = [id] }
                if store.selectedAsset?.localIdentifier != id { store.selectAssetFromGrid(asset, isEditing: parent.isEditing) }
            }
        }
        func handleDoubleClick(asset: PHAsset) {
            let store = parent.store; store.isAllSelected = false; store.selectedAssetIDs = [asset.localIdentifier]; parent.onOpenEdit(asset)
        }
    }
}
