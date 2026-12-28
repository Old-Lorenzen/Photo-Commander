import SwiftUI
import AppKit
import Photos
import ImageIO
import UniformTypeIdentifiers

struct NativePhotoGridView: NSViewRepresentable {
    let assets: [PHAsset]
    let listRevision: Int
    @ObservedObject var store: LibraryStore
    let thumbSize: Double
    let isEditing: Bool
    let onOpenEdit: (PHAsset) -> Void

    func makeCoordinator() -> Coordinator { Coordinator(parent: self) }

    func makeNSView(context: Context) -> NSScrollView {
        let scroll = NSScrollView(); scroll.hasVerticalScroller = true; scroll.drawsBackground = false
        scroll.automaticallyAdjustsContentInsets = false; scroll.contentInsets = NSEdgeInsets(top: 16, left: 16, bottom: 16, right: 16)
        let layout = NSCollectionViewFlowLayout(); layout.minimumInteritemSpacing = 8; layout.minimumLineSpacing = 8; layout.itemSize = NSSize(width: thumbSize, height: thumbSize)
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

        // Comparing only count + first/last ID missed album switches where two views happened to
        // share those three values, leaving the previous album's cells on screen. The store bumps
        // gridListRevision on every asset/filter change, so all switches are detected in O(1).
        let listChanged = coord.lastRevision != listRevision ||
            coord.assets.count != assets.count ||
            coord.assets.first?.localIdentifier != assets.first?.localIdentifier ||
            coord.assets.last?.localIdentifier != assets.last?.localIdentifier

        if listChanged {
            coord.lastRevision = listRevision
            coord.lastSelectionHash = -1
            coord.rebuildIndex(with: assets)
            let savedOrigin = scroll.contentView.bounds.origin
            let currentTarget = store.selectedAsset?.localIdentifier ?? store.selectedAssetIDs.first
            cv.reloadData()
            cv.layoutSubtreeIfNeeded()
            if !assets.isEmpty {
                coord.lastScrolledTargetID = currentTarget
                let maxY = max(0, cv.bounds.height - scroll.contentView.bounds.height)
                let clamped = NSPoint(x: savedOrigin.x, y: min(maxY, max(0, savedOrigin.y)))
                scroll.contentView.scroll(to: clamped)
                scroll.reflectScrolledClipView(scroll.contentView)
            } else {
                coord.lastScrolledTargetID = nil
            }
        } else {
            var h = Hasher()
            h.combine(store.isAllSelected)
            h.combine(store.selectedAssetIDs)
            let selHash = h.finalize()
            if selHash != coord.lastSelectionHash {
                coord.lastSelectionHash = selHash
                coord.refreshVisibleSelectionOnly()
            }
        }
    }

    @MainActor
    final class Coordinator: NSObject, NSCollectionViewDataSource, NSCollectionViewDelegateFlowLayout, NSCollectionViewPrefetching {
        var parent: NativePhotoGridView; weak var collectionView: InteractivePhotoCollectionView?
        var assets: [PHAsset] = []
        var lastRevision: Int = -1
        var lastSelectionHash: Int = -1
        var idToIndex: [String: Int] = [:]
        var lastScrolledTargetID: String?
        var anchorAssetID: String?
        private let prefetcher = PHCachingImageManager()

        init(parent: NativePhotoGridView) { self.parent = parent }

        func rebuildIndex(with newAssets: [PHAsset]) {
            assets = newAssets
            var map: [String: Int] = [:]
            map.reserveCapacity(newAssets.count)
            for (idx, a) in newAssets.enumerated() { map[a.localIdentifier] = idx }
            idToIndex = map
        }

        func refreshVisibleSelectionOnly() {
            guard let cv = collectionView else { return }
            let st = parent.store
            let multi = st.effectiveSelectedCount > 1
            for ip in cv.indexPathsForVisibleItems() where ip.item < assets.count {
                if let item = cv.item(at: ip) as? PhotoGridCellItem {
                    let id = assets[ip.item].localIdentifier
                    let isSel = st.isAllSelected || st.selectedAssetIDs.contains(id)
                    item.applySelectionStyle(isSelected: isSel, showMultiCheck: isSel && multi)
                }
            }
        }

        func collectionView(_ collectionView: NSCollectionView, numberOfItemsInSection section: Int) -> Int { assets.count }

        func collectionView(_ collectionView: NSCollectionView, itemForRepresentedObjectAt indexPath: IndexPath) -> NSCollectionViewItem {
            guard let item = collectionView.makeItem(withIdentifier: PhotoGridCellItem.reuseID, for: indexPath) as? PhotoGridCellItem else { return NSCollectionViewItem() }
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
                var nextIDs = store.isAllSelected ? Set(idToIndex.keys) : store.selectedAssetIDs
                if store.isAllSelected { store.isAllSelected = false }
                if nextIDs.contains(id) {
                    nextIDs.remove(id)
                    store.selectedAssetIDs = nextIDs
                    if store.selectedAsset?.localIdentifier == id {
                        if let fallback = assets.first(where: { nextIDs.contains($0.localIdentifier) }) {
                            anchorAssetID = fallback.localIdentifier
                            store.selectAssetFromGrid(fallback, isEditing: false)
                        } else {
                            anchorAssetID = nil
                            store.selectedAsset = nil
                        }
                    }
                } else {
                    nextIDs.insert(id)
                    store.selectedAssetIDs = nextIDs
                    anchorAssetID = id
                    store.selectAssetFromGrid(asset, isEditing: false)
                }
            } else if flags.contains(.shift),
                      let anchor = anchorAssetID ?? store.selectedAsset?.localIdentifier ?? store.selectedAssetIDs.first,
                      let idxA = idToIndex[anchor],
                      let idxB = idToIndex[id] {
                if store.isAllSelected { store.isAllSelected = false }
                let sliceIDs = assets[min(idxA, idxB)...max(idxA, idxB)].map(\.localIdentifier)
                store.selectedAssetIDs.formUnion(sliceIDs)
                store.selectAssetFromGrid(asset, isEditing: false)
            } else {
                if store.isAllSelected { store.isAllSelected = false }
                store.selectedAssetIDs = [id]
                anchorAssetID = id
                store.selectAssetFromGrid(asset, isEditing: false)
            }
            refreshVisibleSelectionOnly()
        }

        func handleDoubleClick(asset: PHAsset) {
            let store = parent.store; store.isAllSelected = false; store.selectedAssetIDs = [asset.localIdentifier]; parent.onOpenEdit(asset)
        }
    }
}
