import Foundation
import Photos
import Vision
import CoreImage
import AppKit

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
        guard let data = try? JSONEncoder().encode(list) else { return }
        // The folder was never created, so every write failed silently and smart albums vanished
        // on relaunch. Create it, and report a real failure instead of swallowing it.
        let dir = customSmartAlbumsURL.deletingLastPathComponent()
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        do {
            try data.write(to: customSmartAlbumsURL, options: .atomic)
        } catch {
            statusText = "Kunne ikke gemme smarte albummer: \(error.localizedDescription)"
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

    /// The single matcher behind both the sheet's live count and the album contents, so the
    /// number you see while building is the number you get. `opts` lets callers reuse a sort.
    nonisolated static func evaluateSmartRules(_ rules: [SmartRule], matchAll: Bool, opts: PHFetchOptions? = nil, ratingsSnap: [String: Int] = [:]) -> [PHAsset] {
        guard !rules.isEmpty else { return [] }
        let sidecarDir = FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent("Desktop/Photo Comandor/sidecars")
        let sidecars = Set((try? FileManager.default.contentsOfDirectory(atPath: sidecarDir.path)) ?? [])
        // One query per text rule, not one per photo.
        var textSets: [UUID: Set<String>] = [:]
        for r in rules {
            let v = r.value.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !v.isEmpty else { continue }
            switch r.field {
            case .personOrPet: textSets[r.id] = ApplePhotosKeywordReader.assetsMatchingApplePersonOrPet(v)
            case .keyword: textSets[r.id] = ApplePhotosKeywordReader.matchingAssetUUIDs(forKeyword: v)
            case .caption: textSets[r.id] = ApplePhotosKeywordReader.assetsMatchingCaption(v)
            case .scene: textSets[r.id] = ApplePhotosKeywordReader.assetsMatchingSceneWords(v)
            default: break
            }
        }
        var notInAlbum: Set<String>? = nil
        var inAnyAlbum: Set<String> = []
        if rules.contains(where: { $0.field == .album }) {
            if let ids = ApplePhotosKeywordReader.assetsNotInAnyAlbumIDs() {
                notInAlbum = Set(ids)
            } else {
                PHAssetCollection.fetchAssetCollections(with: .album, subtype: .any, options: nil).enumerateObjects { col, _, _ in
                    PHAsset.fetchAssets(in: col, options: nil).enumerateObjects { item, _, _ in inAnyAlbum.insert(item.localIdentifier) }
                }
            }
        }
        let all = PHAsset.fetchAssets(with: opts)
        var out: [PHAsset] = []
        all.enumerateObjects { a, _, _ in
            var verdicts: [Bool] = []
            for r in rules {
                switch r.field {
                case .personOrPet, .keyword, .caption, .scene:
                    let v = r.value.trimmingCharacters(in: .whitespacesAndNewlines)
                    if v.isEmpty { continue }
                    // PhotoKit local identifiers are "<UUID>/L0/001"; the SQL queries return the
                    // bare UUID, so compare both or a keyword rule matched nothing.
                    let shortID = String(a.localIdentifier.prefix(36)).uppercased()
                    let set = textSets[r.id]
                    let hit = (set?.contains(a.localIdentifier) ?? false) || (set?.contains(shortID) ?? false)
                    verdicts.append((r.op == .excludes || r.op == .isNotEqual) ? !hit : hit)
                case .album:
                    let isIn = notInAlbum.map { !$0.contains(a.localIdentifier) } ?? inAnyAlbum.contains(a.localIdentifier)
                    verdicts.append((r.op == .excludes || r.op == .isNotEqual) ? isIn : !isIn)
                default:
                    verdicts.append(LibraryStore.assetMatchesRule(r, asset: a, sidecars: sidecars, ratings: ratingsSnap))
                }
            }
            guard !verdicts.isEmpty else { return }
            if (matchAll ? verdicts.allSatisfy { $0 } : verdicts.contains(true)) { out.append(a) }
        }
        return out
    }

    func createMultiRuleSmartAlbum(title: String, matchAll: Bool, rules: [SmartRule], parentFolderID: String? = nil) {
        let clean = title.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !clean.isEmpty, !rules.isEmpty else { return }
        var list = loadCustomSmartAlbums()
        let item = CustomSmartAlbum(title: clean, parentFolderID: parentFolderID, matchAll: matchAll, rules: rules)
        list.append(item)
        saveCustomSmartAlbums(list)
        guard loadCustomSmartAlbums().contains(where: { $0.id == item.id }) else {
            statusText = "Kunne ikke gemme smart album '\(clean)'"
            return
        }
        invalidateAlbumCache(for: item.id)
        loadAlbums()
        selectedAlbumID = item.id
        statusText = "Oprettede smart album: \(clean)"
    }

    func updateMultiRuleSmartAlbum(id: String, title: String, matchAll: Bool, rules: [SmartRule]) {
        let clean = title.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !clean.isEmpty, !rules.isEmpty else { return }
        var list = loadCustomSmartAlbums()
        guard let idx = list.firstIndex(where: { $0.id == id }) else { return }
        list[idx].title = clean
        list[idx].matchAll = matchAll
        list[idx].rules = rules
        saveCustomSmartAlbums(list)
        invalidateAlbumCache(for: id)
        loadAlbums()
        if selectedAlbumID == id { loadAssets() }
        statusText = "Opdaterede smart album: \(clean)"
    }

    /// Does one asset satisfy one rule? Used by the multi-rule smart albums, which mirror
    /// Photos' "match all / any of the following" behaviour instead of a single fixed criterion.
    nonisolated static func assetMatchesRule(_ r: SmartRule, asset a: PHAsset, sidecars: Set<String>, ratings: [String: Int]) -> Bool {
        let aid = a.localIdentifier
        let safeFile = aid.replacingOccurrences(of: "/", with: "_") + ".json"
        let fn = ((a.value(forKey: "filename") as? String) ?? "").lowercased()
        let ext = (fn as NSString).pathExtension
        let rawExts: Set<String> = ["nef", "dng", "arw", "cr2", "cr3", "raf", "orf", "rw2", "pef"]
        let cal = Calendar.current, now = Date()
        let negate = (r.op == .isNotEqual || r.op == .excludes || r.op == .notWithinLast)
        func wrap(_ hit: Bool) -> Bool { negate ? !hit : hit }
        switch r.field {
        case .photo:
            let flag: Bool = {
                switch r.value.lowercased() {
                case "favorit": return a.isFavorite
                case "redigeret": return a.hasAdjustments || sidecars.contains(safeFile)
                case "skjult": return a.isHidden
                case "raw": return rawExts.contains(ext) || PHAssetResource.assetResources(for: a).contains(where: { rawExts.contains(($0.originalFilename as NSString).pathExtension.lowercased()) })
                case "hdr": return a.mediaSubtypes.contains(.photoHDR)
                case "live photo": return a.mediaSubtypes.contains(.photoLive)
                case "portræt": return a.mediaSubtypes.contains(.photoDepthEffect)
                case "skærmbillede": return a.mediaSubtypes.contains(.photoScreenshot)
                case "video": return a.mediaType == .video
                case "panorama": return a.mediaSubtypes.contains(.photoPanorama)
                case "billedserie": return a.representsBurst
                default: return a.isFavorite
                }
            }()
            return wrap(flag)
        case .dateAdded, .dateCaptured:
            guard let d = (r.field == .dateAdded) ? (a.modificationDate ?? a.creationDate) : a.creationDate else { return false }
            let comp: Calendar.Component = r.unit == .days ? .day : (r.unit == .weeks ? .weekOfYear : (r.unit == .months ? .month : .year))
            let cut = cal.date(byAdding: comp, value: -max(1, r.amount), to: now) ?? now
            return wrap(d >= cut)
        case .rating:
            let rv = ratings[aid] ?? (a.isFavorite ? 5 : 0)
            if r.op == .atMost { return rv <= max(0, r.amount) }
            if r.op == .isEqual { return rv == max(0, r.amount) }
            return rv >= max(0, r.amount)
        case .album:
            let ids = ApplePhotosKeywordReader.assetsNotInAnyAlbumIDs() ?? []
            return wrap(ids.contains(aid))
        case .gps:
            return wrap(a.location != nil)
        case .personOrPet, .keyword, .caption, .scene:
            // These need one query per rule, not per asset; the caller supplies the precomputed set.
            return true
        }
    }

    func createCustomSmartAlbum(title: String, criterion: SmartCriterion, keyword: String? = nil) {
        let clean = title.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !clean.isEmpty else { return }
        var list = loadCustomSmartAlbums()
        let kw = (keyword ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
        let item = CustomSmartAlbum(title: clean, criterion: criterion, keyword: kw.isEmpty ? nil : kw)
        list.append(item)
        saveCustomSmartAlbums(list)
        // Re-read what actually landed on disk: if the write failed, the album must not appear
        // to have been created.
        guard loadCustomSmartAlbums().contains(where: { $0.id == item.id }) else {
            statusText = "Kunne ikke gemme smart album '\(clean)' — se fejlen nedenfor"
            return
        }
        loadAlbums()
        selectedAlbumID = item.id
        statusText = criterion == .appleKeyword
            ? "Created Smart Album: \(clean) (keyword: \(item.keyword ?? ""))"
            : "Created Smart Album: \(clean)"
    }

    /// Keywords that actually have photos behind them, so the picker is not a guessing game.
    func availableAppleKeywords() -> [String] {
        ApplePhotosKeywordReader.fetchAllAppleKeywords()
    }

    func availableCaptions() -> [String] {
        ApplePhotosKeywordReader.fetchAllCaptions()
    }

    func availableApplePeople() -> [String] {
        ApplePhotosKeywordReader.fetchAllPersonNames()
    }

    func availableSceneWords() -> [String] {
        ApplePhotosKeywordReader.availableSceneWords()
    }

    /// Writes the text you type for a photo into Photos as its caption, so Apple's own search
    /// finds it too — not only this app.
    func setCaption(_ text: String, forAsset localID: String) {
        let clean = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard let asset = PHAsset.fetchAssets(withLocalIdentifiers: [localID], options: nil).firstObject else { return }
        // PhotoKit has no caption setter; the caption is an asset description, which Photos
        // exposes only through the change block's request object on macOS 14+.
        PHPhotoLibrary.shared().performChanges({
            let req = PHAssetChangeRequest(for: asset)
            req.setValue(clean.isEmpty ? nil : clean, forKey: "description")
        }) { ok, err in
            DispatchQueue.main.async {
                self.statusText = ok
                    ? (clean.isEmpty ? "Caption removed" : "Caption saved to Photos")
                    : "Could not save caption: \(err?.localizedDescription ?? "unknown error")"
            }
        }
    }

    /// Learns which Apple scene identifiers stand for the content word `word`, using Vision on
    /// this library's own photos. Apple stores scene ids as bare integers with no label table,
    /// so this is how a typed word like "dog" becomes a rule that returns photos.
    func learnSceneWord(_ word: String, sampleLimit: Int = 400) {
        let clean = word.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        guard clean.count >= 2 else { return }
        statusText = "Analyserer '\(clean)' …"
        Task.detached(priority: .userInitiated) { [weak self] in
            guard let self else { return }
            let opts = PHFetchOptions()
            opts.sortDescriptors = [NSSortDescriptor(key: "creationDate", ascending: false)]
            opts.fetchLimit = sampleLimit
            var assets: [PHAsset] = []
            PHAsset.fetchAssets(with: .image, options: opts).enumerateObjects { a, _, _ in assets.append(a) }

            var hits: [Int: Int] = [:]
            let mgr = PHImageManager.default()
            let reqOpts = PHImageRequestOptions()
            reqOpts.deliveryMode = .fastFormat
            reqOpts.resizeMode = .fast
            reqOpts.isSynchronous = true
            let classReq = VNClassifyImageRequest()

            for a in assets {
                var cg: CGImage?
                mgr.requestImage(for: a, targetSize: CGSize(width: 224, height: 224), contentMode: .aspectFit, options: reqOpts) { im, _ in
                    cg = im?.cgImage(forProposedRect: nil, context: nil, hints: nil)
                }
                guard let cg else { continue }
                let handler = VNImageRequestHandler(cgImage: cg, options: [:])
                try? handler.perform([classReq])
                let matched = (classReq.results ?? []).contains { obs in
                    obs.confidence > 0.25 && obs.identifier.lowercased().replacingOccurrences(of: "_", with: " ").contains(clean)
                }
                if matched {
                    for id in ApplePhotosKeywordReader.sceneIdentifiers(forAsset: a.localIdentifier) { hits[id, default: 0] += 1 }
                }
            }
            // Keep the ids that keep turning up: a real category beats a coincidental one.
            let sorted = hits.sorted { $0.value > $1.value }
            let keep = sorted.prefix(24).filter { $0.value >= 2 }.map(\.key)
            var map = ApplePhotosKeywordReader.loadSceneMap()
            map[clean] = keep
            ApplePhotosKeywordReader.saveSceneMap(map)
            await MainActor.run {
                self.statusText = keep.isEmpty
                    ? "Fandt ingen scener for '\(clean)' i de \(assets.count) nyeste billeder"
                    : "'\(clean)' lært: \(keep.count) scene-id'er fra \(assets.count) billeder"
            }
        }
    }

    /// Edits a smart album's rule and search word — Photos lets you change a smart album after
    /// making it, and here it was fixed at creation with no way back.
    func updateCustomSmartAlbum(id: String, title: String? = nil, criterion: SmartCriterion? = nil, keyword: String? = nil) {
        var list = loadCustomSmartAlbums()
        guard let idx = list.firstIndex(where: { $0.id == id }) else { return }
        if let title {
            let clean = title.trimmingCharacters(in: .whitespacesAndNewlines)
            if !clean.isEmpty { list[idx].title = clean }
        }
        if let criterion { list[idx].criterion = criterion }
        if let keyword {
            let kw = keyword.trimmingCharacters(in: .whitespacesAndNewlines)
            list[idx].keyword = kw.isEmpty ? nil : kw
        }
        saveCustomSmartAlbums(list)
        loadAlbums()
        if selectedAlbumID == id { loadAssets() }
        statusText = "Smart album updated"
    }

    func updateCustomSmartAlbumKeyword(id: String, keyword: String?) {
        var list = loadCustomSmartAlbums()
        guard let idx = list.firstIndex(where: { $0.id == id }) else { return }
        let kw = (keyword ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
        list[idx].keyword = kw.isEmpty ? nil : kw
        saveCustomSmartAlbums(list)
        if selectedAlbumID == id { loadAssets() }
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
        popup.addItem(withTitle: "None (Library Only)")
        popup.addItem(withTitle: "+ New Album...")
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
    /// Measured statistics of the frame being enhanced, so Auto Enhance reacts to THIS photo
    /// instead of to Apple's generic filter suggestion (which produced near-identical recipes
    /// for a night shot and a snow scene).
    struct ToneStats {
        var mean: Double = 0.5        // mean luma, 0...1
        var p01: Double = 0.0
        var p99: Double = 1.0
        var shadowClip: Double = 0.0  // fraction of pixels crushed at black
        var highlightClip: Double = 0.0
        var saturation: Double = 0.3
        var castX: Double = 0.0       // >0 = too warm/yellow, <0 = too cool/blue
        var castY: Double = 0.0       // >0 = too green, <0 = too magenta
    }

    /// Reads a small, downscaled render of the source and measures its tone, colour cast,
    /// clipping and saturation.
    nonisolated static func measureToneStats(_ image: CIImage, context: CIContext) -> ToneStats? {
        let target: CGFloat = 192
        let m = max(image.extent.width, image.extent.height)
        guard m > 1 else { return nil }
        let scaled = image.transformed(by: CGAffineTransform(scaleX: target / m, y: target / m))
        let rect = scaled.extent.integral
        guard let cg = context.createCGImage(scaled, from: rect) else { return nil }
        let w = cg.width, h = cg.height
        guard w > 8, h > 8 else { return nil }
        var buf = [UInt8](repeating: 0, count: w * h * 4)
        guard let cs = CGColorSpace(name: CGColorSpace.sRGB),
              let ctx = CGContext(data: &buf, width: w, height: h, bitsPerComponent: 8, bytesPerRow: w * 4,
                                  space: cs, bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue) else { return nil }
        ctx.draw(cg, in: CGRect(x: 0, y: 0, width: w, height: h))

        var luma = [Double](); luma.reserveCapacity(w * h)
        var sumR = 0.0, sumG = 0.0, sumB = 0.0
        var satSum = 0.0
        var shadowClip = 0.0, highlightClip = 0.0
        let n = Double(w * h)
        var i = 0
        while i < buf.count {
            let r = Double(buf[i]) / 255.0, g = Double(buf[i + 1]) / 255.0, b = Double(buf[i + 2]) / 255.0
            i += 4
            sumR += r; sumG += g; sumB += b
            let mx = max(r, max(g, b)), mn = min(r, min(g, b))
            satSum += mx > 0.0001 ? (mx - mn) / mx : 0
            let y = 0.2126 * r + 0.7152 * g + 0.0722 * b
            luma.append(y)
            if y < 0.02 { shadowClip += 1 }
            if y > 0.985 { highlightClip += 1 }
        }
        luma.sort()
        func pct(_ p: Double) -> Double { luma[min(luma.count - 1, max(0, Int(p * Double(luma.count - 1))))] }
        var st = ToneStats()
        st.mean = luma.reduce(0, +) / Double(luma.count)
        st.p01 = pct(0.01); st.p99 = pct(0.99)
        st.shadowClip = shadowClip / n; st.highlightClip = highlightClip / n
        st.saturation = satSum / n
        // Cast from the mean of a grey-world reference (only trusted on frames that have colour).
        let mr = sumR / n, mg = sumG / n, mb = sumB / n
        let grey = max(0.02, (mr + mg + mb) / 3.0)
        st.castX = (mb - mr) / grey           // blue minus red: positive = too cool
        st.castY = (mg - (mr + mb) / 2.0) / grey
        return st
    }

    func autoEnhance() {
        guard let src = proxyCIImage else { return }
        // Measure the source once; fall back to Apple's suggestion only if measuring fails.
        let stats = Self.measureToneStats(src, context: ciContext) ?? ToneStats()
        let filters = src.autoAdjustmentFilters(options: [.enhance: true, .redEye: false])
        var evShift: Double = 0.0
        var vibShift: Double = 0.0
        var hiVal: Double = 1.0
        var shVal: Double = 0.0
        var contVal: Double = 1.0
        var tempVal: Double = 6500.0
        var tintVal: Double = 0.0

        for f in filters {
            switch f.name {
            case "CIExposureAdjust":
                if let ev = f.value(forKey: kCIInputEVKey) as? Double { evShift = max(-1.2, min(1.2, ev * 0.85)) }
            case "CIVibrance":
                if let amt = f.value(forKey: "inputAmount") as? Double { vibShift = max(-0.4, min(0.45, amt * 0.8)) }
            case "CIHighlightShadowAdjust":
                if let hi = f.value(forKey: "inputHighlightAmount") as? Double { hiVal = max(0.55, min(1.15, hi)) }
                if let sh = f.value(forKey: "inputShadowAmount") as? Double { shVal = max(-0.3, min(0.45, sh * 0.75)) }
            case "CIColorControls":
                if let c = f.value(forKey: kCIInputContrastKey) as? Double { contVal = max(0.9, min(1.14, 1.0 + (c - 1.0) * 0.65)) }
            case "CITemperatureAndTint":
                if let vec = f.value(forKey: "inputTargetNeutral") as? CIVector, vec.count >= 2 {
                    tempVal = max(4800.0, min(8200.0, 6500.0 + (6500.0 - vec.x) * 0.45))
                    tintVal = max(-25.0, min(25.0, -vec.y * 0.45))
                }
            default: break
            }
        }

        // --- Measured corrections on top of Apple's suggestion -------------------------------
        // Exposure: drive the mean luma towards a well-exposed midtone (0.46), but never move more
        // than ~1.6 EV and stop pushing when the highlights are already clipping.
        let targetMean = 0.46
        var measuredEV = log2(targetMean / max(0.05, stats.mean))
        if stats.highlightClip > 0.02 && measuredEV > 0 { measuredEV *= 0.35 }
        if stats.shadowClip > 0.10 && measuredEV < 0 { measuredEV *= 0.4 }
        measuredEV = max(-1.6, min(1.6, measuredEV))
        let finalEV = max(-1.6, min(1.6, evShift * 0.35 + measuredEV * 0.75))

        // Shadows/highlights follow the measured clipping instead of a fixed nudge.
        let measuredShadows = stats.shadowClip > 0.05 ? min(0.45, stats.shadowClip * 1.6) : 0.0
        let measuredHighlights = stats.highlightClip > 0.01 ? max(0.55, 1.0 - stats.highlightClip * 2.2) : 1.0

        // Contrast: low-contrast frames get more, already-punchy frames get little.
        let spread = max(0.0, stats.p99 - stats.p01)
        let measuredContrast = max(0.92, min(1.16, 1.0 + (0.72 - spread) * 0.35))

        // Colour: neutralise only the cast that is actually there, and add vibrance to flat colour.
        let measuredWarmth = 6500.0 + max(-900.0, min(900.0, stats.castX * 2600.0))
        let measuredTint = max(-18.0, min(18.0, -stats.castY * 90.0))
        let measuredVibrance = max(0.0, min(0.45, (0.34 - stats.saturation) * 1.1))

        recipe.brilliance = 0.0; recipe.brightness = 0.0
        recipe.exposure = (finalEV * 100).rounded() / 100
        recipe.contrast = (max(0.9, min(1.18, contVal * 0.35 + measuredContrast * 0.65)) * 100).rounded() / 100
        recipe.definition = max(0.04, min(0.14, 0.06 + (0.5 - stats.saturation) * 0.06))
        recipe.highlights = (max(0.55, min(1.15, hiVal * 0.4 + measuredHighlights * 0.6)) * 100).rounded() / 100
        recipe.shadows = (max(-0.3, min(0.45, shVal * 0.4 + measuredShadows * 0.6)) * 100).rounded() / 100
        recipe.blackPoint = stats.shadowClip > 0.08 ? 0.0 : 0.012
        recipe.warmth = (tempVal * 0.35 + measuredWarmth * 0.65).rounded()
        recipe.tint = (tintVal * 0.4 + measuredTint * 0.6).rounded()
        recipe.vibrance = (max(vibShift * 0.35, measuredVibrance) * 100).rounded() / 100

        renderPreview()
        statusText = String(format: "Auto Enhanced (EV %+.2f, %.0fK, mean %.2f)", recipe.exposure, recipe.warmth, stats.mean)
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
