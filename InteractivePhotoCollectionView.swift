import AppKit
import Photos

final class InteractivePhotoCollectionView: NSCollectionView {
    var onDoubleClickAsset: ((PHAsset) -> Void)?
    var onClickAsset: ((PHAsset, NSEvent.ModifierFlags) -> Void)?
    var assetAtIndexPath: ((IndexPath) -> PHAsset?)?
    private var mouseDownPoint: NSPoint?
    private var mouseDownAsset: PHAsset?
    private var pendingSingleClickOnMouseUp: Bool = false

    override func mouseDown(with event: NSEvent) {
        let pt = convert(event.locationInWindow, from: nil)
        mouseDownPoint = pt
        pendingSingleClickOnMouseUp = false

        if let ip = indexPathForItem(at: pt), let asset = assetAtIndexPath?(ip) {
            mouseDownAsset = asset
            if event.clickCount >= 2 {
                onDoubleClickAsset?(asset)
            } else {
                let noModifiers = event.modifierFlags.intersection([.command, .shift]).isEmpty
                let isAlreadyInMultiSelection = (LibraryStore.shared?.selectedAssetIDs.contains(asset.localIdentifier) ?? false)
                    && ((LibraryStore.shared?.effectiveSelectedCount ?? 0) > 1)

                if noModifiers && isAlreadyInMultiSelection {
                    pendingSingleClickOnMouseUp = true
                } else {
                    onClickAsset?(asset, event.modifierFlags)
                }
            }
            window?.makeFirstResponder(self)
            return
        }
        mouseDownAsset = nil
        if event.modifierFlags.intersection([.command, .shift]).isEmpty {
            LibraryStore.shared?.clearSelection()
        }
        super.mouseDown(with: event)
    }

    override func mouseDragged(with event: NSEvent) {
        guard let start = mouseDownPoint, let asset = mouseDownAsset else {
            super.mouseDragged(with: event)
            return
        }
        let pt = convert(event.locationInWindow, from: nil)
        if hypot(pt.x - start.x, pt.y - start.y) > 5.0 {
            mouseDownPoint = nil
            pendingSingleClickOnMouseUp = false

            let dragIDs: [String]
            if let st = LibraryStore.shared {
                if st.isAllSelected {
                    dragIDs = st.assets.map(\.localIdentifier)
                } else if st.selectedAssetIDs.contains(asset.localIdentifier) && st.selectedAssetIDs.count > 1 {
                    dragIDs = Array(st.selectedAssetIDs)
                } else {
                    dragIDs = [asset.localIdentifier]
                }
                st.draggingAssetIDs = dragIDs
            } else {
                dragIDs = [asset.localIdentifier]
            }

            var draggingItems: [NSDraggingItem] = []
            for (offset, id) in dragIDs.enumerated() {
                let pbItem = NSPasteboardItem()
                pbItem.setString(id, forType: .string)
                let dItem = NSDraggingItem(pasteboardWriter: pbItem)
                let thumb = GridThumbCache.shared.object(forKey: id as NSString)
                    ?? NSImage(systemSymbolName: "photo", accessibilityDescription: nil)
                    ?? NSImage()
                let cascade = CGFloat(min(offset, 5)) * 4.0
                dItem.setDraggingFrame(NSRect(x: pt.x - 32 + cascade, y: pt.y - 32 - cascade, width: 64, height: 64), contents: thumb)
                draggingItems.append(dItem)
            }
            beginDraggingSession(with: draggingItems, event: event, source: self)
            return
        }
        super.mouseDragged(with: event)
    }

    override func mouseUp(with event: NSEvent) {
        if pendingSingleClickOnMouseUp, let asset = mouseDownAsset {
            pendingSingleClickOnMouseUp = false
            onClickAsset?(asset, event.modifierFlags)
        }
        mouseDownPoint = nil
        mouseDownAsset = nil
        super.mouseUp(with: event)
    }

    override func draggingSession(_ session: NSDraggingSession, sourceOperationMaskFor context: NSDraggingContext) -> NSDragOperation {
        context == .withinApplication ? [.move, .copy] : [.copy]
    }
}
