import AppKit
import Photos

extension InteractivePhotoCollectionView {
    override func menu(for event: NSEvent) -> NSMenu? {
        let pt = convert(event.locationInWindow, from: nil)
        guard let ip = indexPathForItem(at: pt), let asset = assetAtIndexPath?(ip), let st = LibraryStore.shared else {
            return super.menu(for: event)
        }
        if !(st.isAllSelected || st.selectedAssetIDs.contains(asset.localIdentifier)) {
            st.isAllSelected = false
            st.selectedAssetIDs = [asset.localIdentifier]
            st.selectAssetFromGrid(asset, isEditing: false)
        }
        let count = max(1, st.effectiveSelectedCount)
        let menu = NSMenu()

        func addItem(_ title: String, action: Selector, obj: Any? = nil, enabled: Bool = true) {
            let item = NSMenuItem(title: title, action: action, keyEquivalent: "")
            item.target = self
            item.representedObject = obj
            item.isEnabled = enabled
            menu.addItem(item)
        }

        addItem("Edit Photo", action: #selector(ctxEditPhoto(_:)), obj: asset)
        addItem(count > 1 ? "Rotate \(count) Photos Left (⌘R)" : "Rotate Left (⌘R)", action: #selector(ctxRotateLeft))
        addItem(count > 1 ? "Rotate \(count) Photos Right (⌥⌘R)" : "Rotate Right (⌥⌘R)", action: #selector(ctxRotateRight))
        menu.addItem(.separator())

        addItem(st.isAssetFavorite(asset) ? "Remove Favorite" : "Favorite (.)", action: #selector(ctxToggleFavorite))
        let rateSub = NSMenu()
        for stars in 1...5 {
            let rItem = NSMenuItem(title: String(repeating: "★", count: stars), action: #selector(ctxSetRating(_:)), keyEquivalent: "")
            rItem.target = self; rItem.tag = stars
            rateSub.addItem(rItem)
        }
        rateSub.addItem(.separator())
        let clearR = NSMenuItem(title: "Clear Rating", action: #selector(ctxSetRating(_:)), keyEquivalent: "")
        clearR.target = self; clearR.tag = 0
        rateSub.addItem(clearR)
        let rateMenu = NSMenuItem(title: "Set Rating", action: nil, keyEquivalent: "")
        rateMenu.submenu = rateSub
        menu.addItem(rateMenu)
        addItem("Reject / Unreject (9)", action: #selector(ctxToggleReject))
        menu.addItem(.separator())

        let albums = st.regularUserAlbums()
        if !albums.isEmpty {
            let albSub = NSMenu()
            for (aid, title) in albums {
                let aItem = NSMenuItem(title: title, action: #selector(ctxAddToAlbum(_:)), keyEquivalent: "")
                aItem.target = self; aItem.representedObject = aid
                albSub.addItem(aItem)
            }
            let albMenu = NSMenuItem(title: "Add \(count) Photo(s) to Album", action: nil, keyEquivalent: "")
            albMenu.submenu = albSub
            menu.addItem(albMenu)
        }
        if count >= 2 { addItem("Stack Selected (\(count) Photos)", action: #selector(ctxStackSelected)) }
        if let stack = st.stackForAsset(asset.localIdentifier) {
            addItem(stack.isCollapsed ? "Expand Stack (\(stack.memberIDs.count))" : "Collapse Stack", action: #selector(ctxToggleStack(_:)), obj: stack.id)
            if stack.pickID != asset.localIdentifier { addItem("Promote to Stack Pick", action: #selector(ctxPromotePick(_:)), obj: asset.localIdentifier) }
            addItem("Unstack", action: #selector(ctxUnstack))
        }
        menu.addItem(.separator())

        addItem("Auto-Remove Sensor Dust (\(count))", action: #selector(ctxAutoDust))
        addItem("Copy Adjustments", action: #selector(ctxLiftAdjustments(_:)), obj: asset)
        addItem("Paste Adjustments (\(count))", action: #selector(ctxStampAdjustments), enabled: st.liftedRecipe != nil)
        menu.addItem(.separator())

        addItem(count > 1 ? "Export \(count) Photos (JPG / TIFF / PNG)..." : "Export as JPG / TIFF / PNG...", action: #selector(ctxExport))
        addItem(count > 1 ? "Share \(count) Photos..." : "Share...", action: #selector(ctxShare))
        addItem(count > 1 ? "Rename \(count) Photos..." : "Rename Photo...", action: #selector(ctxRename))
        menu.addItem(.separator())

        if st.selectedAlbumID != "ALL_PHOTOS" && st.selectedAlbumID != "RECENTLY_DELETED" && !st.selectedAlbumID.hasPrefix("SMART_") && !st.isFolderID(st.selectedAlbumID) {
            addItem("Remove from Album (\(count))", action: #selector(ctxRemoveFromAlbum))
        }
        let delTitle = st.selectedAlbumID == "RECENTLY_DELETED" ? "Purge in Apple Photos... (\(count))" : "Move to Trash (\(count))"
        addItem(delTitle, action: #selector(ctxDeleteSelected))

        return menu
    }

    @objc private func ctxEditPhoto(_ sender: NSMenuItem) { if let a = sender.representedObject as? PHAsset { onDoubleClickAsset?(a) } }
    @objc private func ctxRotateLeft() { LibraryStore.shared?.rotate90CCW() }
    @objc private func ctxRotateRight() { LibraryStore.shared?.rotate90CW() }
    @objc private func ctxToggleFavorite() { LibraryStore.shared?.toggleFavorite() }
    @objc private func ctxSetRating(_ sender: NSMenuItem) { LibraryStore.shared?.setRating(sender.tag) }
    @objc private func ctxToggleReject() { LibraryStore.shared?.toggleReject() }
    @objc private func ctxAddToAlbum(_ sender: NSMenuItem) { if let id = sender.representedObject as? String { LibraryStore.shared?.addSelectedAssetsToAlbum(collectionID: id) } }
    @objc private func ctxStackSelected() { LibraryStore.shared?.stackSelectedAssets() }
    @objc private func ctxToggleStack(_ sender: NSMenuItem) { if let sid = sender.representedObject as? UUID { LibraryStore.shared?.toggleStackCollapsed(sid) } }
    @objc private func ctxPromotePick(_ sender: NSMenuItem) { if let aid = sender.representedObject as? String { LibraryStore.shared?.promoteToStackPick(aid) } }
    @objc private func ctxUnstack() { LibraryStore.shared?.unstackSelectedAssets() }
    @objc private func ctxAutoDust() { LibraryStore.shared?.batchAutoDetectDust() }
    @objc private func ctxLiftAdjustments(_ sender: NSMenuItem) { if let a = sender.representedObject as? PHAsset { LibraryStore.shared?.liftFromAsset(a) } }
    @objc private func ctxStampAdjustments() { LibraryStore.shared?.stampToSelectedAssets() }
    @objc private func ctxExport() { LibraryStore.shared?.showExportDialog() }
    @objc private func ctxShare() { LibraryStore.shared?.shareSelectedAssets() }
    @objc private func ctxRename() { NotificationCenter.default.post(name: NSNotification.Name("MenuAction"), object: "renameSelected") }
    @objc private func ctxRemoveFromAlbum() { LibraryStore.shared?.removeSelectedFromCurrentAlbum() }
    @objc private func ctxDeleteSelected() { LibraryStore.shared?.deleteSelectedAssets() }
}
