import Foundation
import Photos

extension LibraryStore {
    var customSmartAlbumsURL: URL {
        FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask).first!.appendingPathComponent("PhotoCommander/smart_albums.json")
    }

    func loadCustomSmartAlbums() -> [CustomSmartAlbum] {
        guard let data = try? Data(contentsOf: customSmartAlbumsURL),
              let list = try? JSONDecoder().decode([CustomSmartAlbum].self, from: data) else { return [] }
        return list
    }

    func saveCustomSmartAlbums(_ list: [CustomSmartAlbum]) {
        if let data = try? JSONEncoder().encode(list) {
            try? data.write(to: customSmartAlbumsURL)
        }
    }

    func createApplePhotosFolder(title: String, parentFolderID: String? = nil) {
        let clean = title.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !clean.isEmpty else { return }
        PHPhotoLibrary.shared().performChanges({
            let req = PHCollectionListChangeRequest.creationRequestForCollectionList(withTitle: clean)
            if let pid = parentFolderID,
               let parent = PHCollectionList.fetchCollectionLists(withLocalIdentifiers: [pid], options: nil).firstObject,
               let parentReq = PHCollectionListChangeRequest(for: parent) {
                parentReq.addChildCollections([req.placeholderForCreatedCollectionList] as NSFastEnumeration)
            }
        }) { ok, err in
            Task { @MainActor in
                if ok { self.loadAlbums(); Task { try? await Task.sleep(nanoseconds: 350_000_000); self.loadAlbums() }; self.statusText = "Created Folder: \(clean)" }
                else { self.statusText = "Folder error: \(err?.localizedDescription ?? "")" }
            }
        }
    }

    func createApplePhotosAlbum(title: String, parentFolderID: String? = nil, addSelected: Bool = true) {
        let clean = title.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !clean.isEmpty else { return }
        let selected = assets.filter { selectedAssetIDs.contains($0.localIdentifier) }
        PHPhotoLibrary.shared().performChanges({
            let req = PHAssetCollectionChangeRequest.creationRequestForAssetCollection(withTitle: clean)
            if addSelected && !selected.isEmpty {
                req.addAssets(selected as NSFastEnumeration)
            }
            if let pid = parentFolderID,
               let parent = PHCollectionList.fetchCollectionLists(withLocalIdentifiers: [pid], options: nil).firstObject,
               let parentReq = PHCollectionListChangeRequest(for: parent) {
                parentReq.addChildCollections([req.placeholderForCreatedAssetCollection] as NSFastEnumeration)
            }
        }) { ok, err in
            Task { @MainActor in
                if ok { self.loadAlbums(); Task { try? await Task.sleep(nanoseconds: 350_000_000); self.loadAlbums() }; self.statusText = "Created Album: \(clean)" }
                else { self.statusText = "Album error: \(err?.localizedDescription ?? "")" }
            }
        }
    }
}

extension LibraryStore {
    func addSelectedPhotos(toAlbumID albumID: String) {
        var selected = isAllSelected ? assets : assets.filter { selectedAssetIDs.contains($0.localIdentifier) }
        if selected.isEmpty, let sel = selectedAsset { selected = [sel] }
        guard !selected.isEmpty,
              let album = PHAssetCollection.fetchAssetCollections(withLocalIdentifiers: [albumID], options: nil).firstObject else { return }
        let _movedIDs = selected.map(\.localIdentifier)
        self.optimisticallyRemovedIDs.formUnion(_movedIDs)
        UserDefaults.standard.set(Array(self.optimisticallyRemovedIDs), forKey: "optimisticallyRemovedIDs")
        LibraryStore.cachedInAnyAlbumIDs = nil
        if self.selectedAlbumID == "SMART_NOT_IN_ALBUM" {
            let _movedSet = Set(_movedIDs)
            self.assets.removeAll { _movedSet.contains($0.localIdentifier) }
            self.selectedAssetIDs.subtract(_movedSet)
            self.isAllSelected = false
            if let cur = self.selectedAsset, _movedSet.contains(cur.localIdentifier) {
                self.selectedAsset = self.assets.first
                if let nxt = self.selectedAsset { self.selectAsset(nxt) }
            }
        }
        PHPhotoLibrary.shared().performChanges({
            PHAssetCollectionChangeRequest(for: album)?.addAssets(selected as NSFastEnumeration)
        }) { ok, _ in
            Task { @MainActor in
                if ok { GridThumbCache.shared.removeObject(forKey: ("ALBUM_COVER_" + albumID) as NSString); self.statusText = "Added \(selected.count) photo(s) to \(album.localizedTitle ?? "Album")" }
            }
        }
    }

    func createCustomSmartAlbum(title: String, criterion: SmartCriterion) {
        let clean = title.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !clean.isEmpty else { return }
        var list = loadCustomSmartAlbums()
        let item = CustomSmartAlbum(title: clean, criterion: criterion)
        list.append(item)
        saveCustomSmartAlbums(list)
        loadAlbums()
        selectedAlbumID = item.id
        statusText = "Created Smart Album: \(clean)"
    }
}

extension LibraryStore {
    func deleteCustomSmartAlbum(id: String) {
        var list = loadCustomSmartAlbums(); list.removeAll { $0.id == id }
        saveCustomSmartAlbums(list); if selectedAlbumID == id { selectedAlbumID = "ALL_PHOTOS" }; loadAlbums()
    }
}

extension LibraryStore {
    func isFolderID(_ id: String) -> Bool {
        func search(_ nodes: [SidebarNode]) -> Bool {
            for n in nodes {
                if n.id == id { return n.isFolder }
                if let kids = n.children, search(kids) { return true }
            }
            return false
        }
        return search(albumTree)
    }
}

import AppKit
import UniformTypeIdentifiers

extension LibraryStore {
    static let supportedImageExts: Set<String> = ["nef", "dng", "cr2", "cr3", "arw", "raf", "orf", "rw2", "jpg", "jpeg", "heic", "png", "tif", "tiff", "mov", "mp4", "m4v"]

    func importFilesFromPanel() {
        let panel = NSOpenPanel()
        panel.title = "Import Photos or Folders into Lorenzens Fotobibliotek"
        panel.canChooseFiles = true
        panel.canChooseDirectories = true
        panel.allowsMultipleSelection = true
        panel.allowedContentTypes = [.image, .rawImage, .movie, .folder]

        let albums = regularUserAlbums()
        let acc = NSView(frame: NSRect(x: 0, y: 0, width: 460, height: 64))
        let lbl = NSTextField(labelWithString: "Add to album:")
        lbl.font = .systemFont(ofSize: 12, weight: .medium)
        lbl.frame = NSRect(x: 12, y: 36, width: 105, height: 20)

        let popup = NSPopUpButton(frame: NSRect(x: 122, y: 33, width: 320, height: 25), pullsDown: false)
        popup.addItem(withTitle: "Ingen (Kun bibliotek)")
        popup.addItem(withTitle: "+ Nyt album...")
        popup.menu?.addItem(.separator())
        for (_, title) in albums { popup.addItem(withTitle: title) }

        let nameField = NSTextField(frame: NSRect(x: 122, y: 6, width: 320, height: 22))
        nameField.placeholderString = "New album name..."
        nameField.isHidden = true

        if let idx = albums.firstIndex(where: { $0.0 == selectedAlbumID }) {
            popup.selectItem(at: idx + 3)
        } else {
            popup.selectItem(at: 0)
        }

        class PopupHandler: NSObject {
            let popup: NSPopUpButton; let field: NSTextField
            init(popup: NSPopUpButton, field: NSTextField) { self.popup = popup; self.field = field }
            @objc func changed() { field.isHidden = (popup.indexOfSelectedItem != 1) }
        }
        let handler = PopupHandler(popup: popup, field: nameField)
        popup.target = handler
        popup.action = #selector(PopupHandler.changed)

        acc.addSubview(lbl); acc.addSubview(popup); acc.addSubview(nameField)
        panel.accessoryView = acc
        panel.isAccessoryViewDisclosed = true

        guard panel.runModal() == .OK else { return }
        let selIdx = popup.indexOfSelectedItem
        if selIdx == 1 {
            let title = nameField.stringValue.trimmingCharacters(in: .whitespacesAndNewlines)
            if !title.isEmpty {
                var newID: String?
                PHPhotoLibrary.shared().performChanges({
                    let req = PHAssetCollectionChangeRequest.creationRequestForAssetCollection(withTitle: title)
                    newID = req.placeholderForCreatedAssetCollection.localIdentifier
                }) { ok, _ in
                    DispatchQueue.main.async {
                        self.importURLs(panel.urls, targetCollectionID: ok ? newID : nil)
                    }
                }
                return
            }
        }
        let chosenID: String? = (selIdx >= 3 && (selIdx - 3) < albums.count) ? albums[selIdx - 3].0 : nil
        importURLs(panel.urls, targetCollectionID: chosenID)
    }

    func importURLs(_ urls: [URL], targetCollectionID: String?) {
        statusText = "Importing files into Apple Photos..."
        let targetAlbum: PHAssetCollection? = (targetCollectionID != nil && targetCollectionID != "ALL_PHOTOS" && !(targetCollectionID!.hasPrefix("SMART_")))
            ? PHAssetCollection.fetchAssetCollections(withLocalIdentifiers: [targetCollectionID!], options: nil).firstObject : nil
        let targetFolder: PHCollectionList? = (targetCollectionID != nil && isFolderID(targetCollectionID!))
            ? PHCollectionList.fetchCollectionLists(withLocalIdentifiers: [targetCollectionID!], options: nil).firstObject : nil

        var looseFiles: [URL] = []
        var folders: [URL] = []
        for u in urls {
            var isDir: ObjCBool = false
            if FileManager.default.fileExists(atPath: u.path, isDirectory: &isDir), isDir.boolValue {
                folders.append(u)
            } else if Self.supportedImageExts.contains(u.pathExtension.lowercased()) {
                looseFiles.append(u)
            }
        }

        PHPhotoLibrary.shared().performChanges({
            var createdPlaceholders: [PHObjectPlaceholder] = []
            for fileURL in looseFiles {
                let isVid = ["mov", "mp4", "m4v"].contains(fileURL.pathExtension.lowercased())
                let req = isVid ? PHAssetChangeRequest.creationRequestForAssetFromVideo(atFileURL: fileURL) : PHAssetChangeRequest.creationRequestForAssetFromImage(atFileURL: fileURL)
                if let ph = req?.placeholderForCreatedAsset { createdPlaceholders.append(ph) }
            }
            if let album = targetAlbum, !createdPlaceholders.isEmpty {
                PHAssetCollectionChangeRequest(for: album)?.addAssets(createdPlaceholders as NSFastEnumeration)
            }
            for folderURL in folders {
                let albumReq = PHAssetCollectionChangeRequest.creationRequestForAssetCollection(withTitle: folderURL.lastPathComponent)
                var folderAssets: [PHObjectPlaceholder] = []
                if let enumerator = FileManager.default.enumerator(at: folderURL, includingPropertiesForKeys: nil) {
                    for case let fURL as URL in enumerator {
                        if Self.supportedImageExts.contains(fURL.pathExtension.lowercased()) {
                            let isVidF = ["mov", "mp4", "m4v"].contains(fURL.pathExtension.lowercased())
                            let aReq = isVidF ? PHAssetChangeRequest.creationRequestForAssetFromVideo(atFileURL: fURL) : PHAssetChangeRequest.creationRequestForAssetFromImage(atFileURL: fURL)
                            if let ph = aReq?.placeholderForCreatedAsset { folderAssets.append(ph) }
                        }
                    }
                }
                if !folderAssets.isEmpty { albumReq.addAssets(folderAssets as NSFastEnumeration) }
                if let parent = targetFolder {
                    PHCollectionListChangeRequest(for: parent)?.addChildCollections([albumReq.placeholderForCreatedAssetCollection] as NSFastEnumeration)
                }
            }
        }) { ok, err in
            Task { @MainActor in
                if ok {
                    self.loadAlbums()
                    self.loadAssets()
                    self.statusText = "Imported \(looseFiles.count) file(s) & \(folders.count) folder(s)!"
                } else {
                    self.statusText = "Import error: \(err?.localizedDescription ?? "Unknown")"
                }
            }
        }
    }
}

extension LibraryStore {
    func moveCollection(sourceID: String, toFolderID targetFolderID: String?) {
        guard sourceID != targetFolderID, sourceID != "ALL_PHOTOS" else { return }

        if sourceID.hasPrefix("SMART_") {
            var list = loadCustomSmartAlbums()
            if let idx = list.firstIndex(where: { $0.id == sourceID }) {
                list[idx].parentFolderID = targetFolderID
                saveCustomSmartAlbums(list)
                loadAlbums()
                statusText = "Moved Smart Album"
            }
            return
        }

        let targetFolder: PHCollectionList? = targetFolderID.flatMap {
            PHCollectionList.fetchCollectionLists(withLocalIdentifiers: [$0], options: nil).firstObject
        }
        let childAlbum = PHAssetCollection.fetchAssetCollections(withLocalIdentifiers: [sourceID], options: nil).firstObject
        let childFolder = PHCollectionList.fetchCollectionLists(withLocalIdentifiers: [sourceID], options: nil).firstObject
        guard let child: PHCollection = childAlbum ?? childFolder else { return }

        PHPhotoLibrary.shared().performChanges({
            if let dest = targetFolder {
                PHCollectionListChangeRequest(for: dest)?.addChildCollections([child] as NSFastEnumeration)
            } else {
                // Move to top-level user collections
                let top = PHCollectionList.fetchTopLevelUserCollections(with: nil)
                if let rootReq = PHCollectionListChangeRequest(forTopLevelCollectionListUserCollections: top) {
                    rootReq.addChildCollections([child] as NSFastEnumeration)
                }
            }
        }) { ok, err in
            Task { @MainActor in
                if ok {
                    self.loadAlbums()
                    self.statusText = "Moved \(child.localizedTitle ?? "Item") into folder!"
                } else {
                    self.statusText = "Move error: \(err?.localizedDescription ?? "")"
                }
            }
        }
    }
}

extension LibraryStore {
    func autoEnhance() {
        guard let src = proxyCIImage else { return }
        // Measure average scene luminance & RGB balance on GPU
        let avg = CIFilter.areaAverage()
        avg.inputImage = src
        avg.extent = src.extent
        var evShift: Double = 0.0
        var tempShift: Double = 6500.0
        var tintShift: Double = 0.0

        if let out = avg.outputImage {
            var pix: UInt32 = 0
            ciContext.render(out, toBitmap: &pix, rowBytes: 4, bounds: CGRect(x: 0, y: 0, width: 1, height: 1), format: .RGBA8, colorSpace: CGColorSpaceCreateDeviceRGB())
            let r = Double(pix & 0xFF) / 255.0
            let g = Double((pix >> 8) & 0xFF) / 255.0
            let b = Double((pix >> 16) & 0xFF) / 255.0
            let luma = max(0.02, 0.2126 * r + 0.7152 * g + 0.0722 * b)

            // Target ~0.42 perceptual mid-gray balance (clamped safely to -1.2...+1.4 EV)
            let rawEV = log2(0.42 / luma) * 0.55
            evShift = max(-1.2, min(1.4, rawEV))

            // Gentle 35% auto white balance cast neutralization
            let mx = max(0.01, max(r, max(g, b)))
            tempShift = max(4200.0, min(8800.0, 6500.0 + ((b - r) / mx) * 1600.0))
            tintShift = max(-40.0, min(40.0, ((g - (r + b) * 0.5) / mx) * 65.0))
        }

        recipe.brilliance = 0.0; recipe.brightness = 0.0
        recipe.exposure = (evShift * 100).rounded() / 100
        recipe.contrast = 1.08; recipe.definition = 0.22
        recipe.highlights = evShift > 0.2 ? 0.72 : 0.88
        recipe.shadows = evShift > 0.1 ? 0.24 : 0.12
        recipe.blackPoint = 0.015; recipe.warmth = tempShift.rounded()
        recipe.tint = tintShift.rounded(); recipe.vibrance = 0.18

        renderPreview()
        statusText = String(format: "Auto Enhanced (EV %+.2f, %.0fK)", recipe.exposure, recipe.warmth)
    }
}

extension LibraryStore {
    func renameCollection(id: String, newTitle: String) {
        let trimmed = newTitle.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty, id != "ALL_PHOTOS" else { return }

        if id.hasPrefix("SMART_") {
            var list = loadCustomSmartAlbums()
            if let idx = list.firstIndex(where: { $0.id == id }) {
                list[idx].title = trimmed
                saveCustomSmartAlbums(list)
                loadAlbums()
                statusText = "Renamed Smart Album to '\(trimmed)'"
            }
            return
        }

        if let album = PHAssetCollection.fetchAssetCollections(withLocalIdentifiers: [id], options: nil).firstObject {
            PHPhotoLibrary.shared().performChanges({
                PHAssetCollectionChangeRequest(for: album)?.title = trimmed
            }) { ok, err in
                Task { @MainActor in
                    if ok { self.loadAlbums(); self.statusText = "Renamed Album to '\(trimmed)'" }
                    else { self.statusText = "Rename error: \(err?.localizedDescription ?? "")" }
                }
            }
        } else if let folder = PHCollectionList.fetchCollectionLists(withLocalIdentifiers: [id], options: nil).firstObject {
            PHPhotoLibrary.shared().performChanges({
                PHCollectionListChangeRequest(for: folder)?.title = trimmed
            }) { ok, err in
                Task { @MainActor in
                    if ok { self.loadAlbums(); self.statusText = "Renamed Folder to '\(trimmed)'" }
                    else { self.statusText = "Rename error: \(err?.localizedDescription ?? "")" }
                }
            }
        }
    }
}

extension LibraryStore {
    func deleteCollection(id: String) {
        guard id != "ALL_PHOTOS" else { return }

        if id.hasPrefix("SMART_") {
            deleteCustomSmartAlbum(id: id)
            if selectedAlbumID == id { selectedAlbumID = "ALL_PHOTOS" }
            statusText = "Deleted Smart Album"
            return
        }

        if let album = PHAssetCollection.fetchAssetCollections(withLocalIdentifiers: [id], options: nil).firstObject {
            PHPhotoLibrary.shared().performChanges({
                PHAssetCollectionChangeRequest.deleteAssetCollections([album] as NSFastEnumeration)
            }) { ok, err in
                Task { @MainActor in
                    if ok {
                        if self.selectedAlbumID == id { self.selectedAlbumID = "ALL_PHOTOS" }
                        self.loadAlbums()
                        self.statusText = "Deleted Album (photos kept in All Photos)"
                    } else {
                        self.statusText = "Delete error: \(err?.localizedDescription ?? "")"
                    }
                }
            }
        } else if let folder = PHCollectionList.fetchCollectionLists(withLocalIdentifiers: [id], options: nil).firstObject {
            PHPhotoLibrary.shared().performChanges({
                PHCollectionListChangeRequest.deleteCollectionLists([folder] as NSFastEnumeration)
            }) { ok, err in
                Task { @MainActor in
                    if ok {
                        if self.selectedAlbumID == id { self.selectedAlbumID = "ALL_PHOTOS" }
                        self.loadAlbums()
                        self.statusText = "Deleted Folder (photos kept in All Photos)"
                    } else {
                        self.statusText = "Delete error: \(err?.localizedDescription ?? "")"
                    }
                }
            }
        }
    }
}
