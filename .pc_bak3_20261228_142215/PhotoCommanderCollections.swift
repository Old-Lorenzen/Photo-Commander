import Foundation
import Photos
import Vision
import CoreImage
import AppKit

private enum SmartAlbumsDiskCache {
    private static let lock = NSLock()
    nonisolated(unsafe) private static var items: [CustomSmartAlbum]?
    static func get() -> [CustomSmartAlbum]? {
        lock.lock(); defer { lock.unlock() }
        return items
    }
    static func set(_ value: [CustomSmartAlbum]?) {
        lock.lock(); defer { lock.unlock() }
        items = value
    }
}

extension LibraryStore {
    var customSmartAlbumsURL: URL {
        FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask).first!.appendingPathComponent("PhotoCommander/smart_albums.json")
    }

    func loadCustomSmartAlbums() -> [CustomSmartAlbum] {
        if let cached = SmartAlbumsDiskCache.get() { return cached }
        guard let data = try? Data(contentsOf: customSmartAlbumsURL),
              let list = try? JSONDecoder().decode([CustomSmartAlbum].self, from: data) else {
            SmartAlbumsDiskCache.set([])
            return []
        }
        SmartAlbumsDiskCache.set(list)
        return list
    }

    func saveCustomSmartAlbums(_ list: [CustomSmartAlbum]) {
        SmartAlbumsDiskCache.set(list)
        guard let data = try? JSONEncoder().encode(list) else { return }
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
                if ok { self.loadAlbums(); self.statusText = "Created Folder: \(clean)" }
                else { self.statusText = "Folder error: \(err?.localizedDescription ?? "")" }
            }
        }
    }

    func createApplePhotosAlbum(title: String, parentFolderID: String? = nil, addSelected: Bool = true) {
        let clean = title.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !clean.isEmpty else { return }
        var picked = isAllSelected ? assets : assets.filter { selectedAssetIDs.contains($0.localIdentifier) }
        if picked.isEmpty, let sel = selectedAsset { picked = [sel] }
        let selected = picked.filter { $0.sourceType == .typeUserLibrary }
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
                if ok { self.loadAlbums(); self.statusText = "Created Album: \(clean)" }
                else { self.statusText = "Album error: \(err?.localizedDescription ?? "")" }
            }
        }
    }
}

extension LibraryStore {
    func addSelectedPhotos(toAlbumID albumID: String) {
        var selected = isAllSelected ? assets : assets.filter { selectedAssetIDs.contains($0.localIdentifier) }
        if selected.isEmpty, let sel = selectedAsset { selected = [sel] }
        addAssets(withIDs: selected.map(\.localIdentifier), toAlbumID: albumID)
    }

    /// Adds assets by local identifier. Used by drag/drop (so the drop works even when
    /// selection changed) and by "Add Selected Photos Here".
    func addAssets(withIDs ids: [String], toAlbumID albumID: String) {
        let uniqueIDs = Array(Set(ids)).filter { !$0.isEmpty }
        guard !uniqueIDs.isEmpty,
              let album = PHAssetCollection.fetchAssetCollections(withLocalIdentifiers: [albumID], options: nil).firstObject else { return }

        let fetched = PHAsset.fetchAssets(withLocalIdentifiers: uniqueIDs, options: nil)
        var validAssets: [PHAsset] = []
        var invalidCount = 0
        fetched.enumerateObjects { asset, _, _ in
            // PhotoKit album mutations require assets in the user library. Cloud-only items are
            // still PHAssets with local identifiers and can be added/moved without forcing a local
            // original download; the library fetches them on demand like Apple Photos.
            if asset.sourceType == .typeUserLibrary { validAssets.append(asset) } else { invalidCount += 1 }
        }

        guard !validAssets.isEmpty else {
            statusText = invalidCount > 0 ? "These photos can't be added to an Apple Photos album" : "No photos to add"
            return
        }

        let movedIDs = validAssets.map(\.localIdentifier)
        LibraryStore.cachedInAnyAlbumIDs = nil

        PHPhotoLibrary.shared().performChanges({
            PHAssetCollectionChangeRequest(for: album)?.addAssets(validAssets as NSFastEnumeration)
        }) { ok, err in
            Task { @MainActor in
                if ok {
                    GridThumbCache.shared.removeObject(forKey: ("ALBUM_COVER_" + albumID) as NSString)
                    LibraryStore.cachedInAnyAlbumIDs = nil
                    self.loadAssets()
                    self.loadAlbums()
                    let extra = invalidCount > 0 ? " (\(invalidCount) not in iCloud library)" : ""
                    self.statusText = "Added \(validAssets.count) photo(s) to \(album.localizedTitle ?? "album")\(extra)"
                } else {
                    self.optimisticallyRemovedIDs.subtract(movedIDs)
                    self.statusText = "Error: Could not add to Album\(err.map { ": \($0.localizedDescription)" } ?? "")"
                }
            }
        }
    }

    /// The single matcher behind both the sheet's live count and the album contents, so the
    /// number you see while building is the number you get. `opts` lets callers reuse a sort.
    nonisolated static func evaluateSmartRules(_ rules: [SmartRule], matchAll: Bool, opts: PHFetchOptions? = nil, ratingsSnap: [String: Int] = [:], scopeAlbumID: String? = nil) -> [PHAsset] {
        let t0 = CFAbsoluteTimeGetCurrent()
        guard !rules.isEmpty else { return [] }
        let needsSidecarList = rules.contains(where: { $0.field == .photo || $0.field == .editState })
        let sidecars: Set<String> = needsSidecarList
            ? Set((try? FileManager.default.contentsOfDirectory(atPath: SidecarFileStore.dir.path)) ?? [])
            : []
        // One query per text rule, not one per photo.
        var textSets: [UUID: Set<String>] = [:]
        var albumNameSets: [UUID: Set<String>] = [:]
        for r in rules {
            let v = r.value.trimmingCharacters(in: .whitespacesAndNewlines)
            switch r.field {
            case .personOrPet:
                if !v.isEmpty { textSets[r.id] = ApplePhotosKeywordReader.assetsMatchingApplePersonOrPet(v) }
            case .keyword:
                if !v.isEmpty { textSets[r.id] = ApplePhotosKeywordReader.matchingAssetUUIDs(forKeyword: v) }
            case .caption:
                if !v.isEmpty { textSets[r.id] = ApplePhotosKeywordReader.assetsMatchingCaption(v) }
            case .scene:
                if !v.isEmpty { textSets[r.id] = ApplePhotosKeywordReader.assetsMatchingSceneWords(v) }
            case .title:
                let titles = ApplePhotosKeywordReader.allAssetTitlesByUUID()
                if v.isEmpty {
                    textSets[r.id] = Set(titles.keys)
                } else {
                    let q = v.lowercased()
                    var hits = Set<String>()
                    for (k, t) in titles where t.lowercased().contains(q) { hits.insert(k) }
                    textSets[r.id] = hits
                }
            case .album:
                let name = v.lowercased()
                let isAny = name.isEmpty || name == "ethvert" || name == "any" || name == "any album" || name == "in any album"
                let isNotInAny = name == "not in any album" || name == "ikke i noget album"
                if !isAny && !isNotInAny {
                    var ids = Set<String>()
                    let cols = PHAssetCollection.fetchAssetCollections(with: .album, subtype: .any, options: nil)
                    cols.enumerateObjects { col, _, _ in
                        let t = (col.localizedTitle ?? "").lowercased()
                        guard t.contains(name) else { return }
                        PHAsset.fetchAssets(in: col, options: nil).enumerateObjects { a, _, _ in ids.insert(a.localIdentifier) }
                    }
                    albumNameSets[r.id] = ids
                }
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
        // Stack info from persisted stacks (non-main-actor safe file read)
        var stackedIDs = Set<String>()
        var stackPickIDs = Set<String>()
        if rules.contains(where: { $0.field == .stack }) {
            let url = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask).first!.appendingPathComponent("PhotoCommander/photo_stacks.json")
            if let data = try? Data(contentsOf: url), let stacks = try? JSONDecoder().decode([PhotoStack].self, from: data) {
                for st in stacks { for id in st.memberIDs { stackedIDs.insert(id) }; stackedIDs.insert(st.pickID); stackPickIDs.insert(st.pickID) }
            }
        }
        var scopeIDs: Set<String>? = nil
        if let scopeAlbumID, !scopeAlbumID.isEmpty {
            if let col = PHAssetCollection.fetchAssetCollections(withLocalIdentifiers: [scopeAlbumID], options: nil).firstObject {
                var ids = Set<String>()
                PHAsset.fetchAssets(in: col, options: nil).enumerateObjects { a, _, _ in ids.insert(a.localIdentifier) }
                scopeIDs = ids
            } else if let folder = PHCollectionList.fetchCollectionLists(withLocalIdentifiers: [scopeAlbumID], options: nil).firstObject {
                var ids = Set<String>()
                let children = PHCollection.fetchCollections(in: folder, options: nil)
                children.enumerateObjects { child, _, _ in
                    if let sub = child as? PHAssetCollection {
                        PHAsset.fetchAssets(in: sub, options: nil).enumerateObjects { a, _, _ in ids.insert(a.localIdentifier) }
                    }
                }
                scopeIDs = ids
            }
        }
        let cal = Calendar.current
        let now = Date()
        let rawExts: Set<String> = ["nef", "dng", "arw", "cr2", "cr3", "raf", "orf", "rw2", "pef"]
        struct PrepRule {
            let rule: SmartRule
            let negate: Bool
            let trimmed: String
            let lowered: String
            let dateCut: Date?
            let targetInt: Int
            let isAnyAlbum: Bool
            let isNotInAnyAlbum: Bool
            let needsStackPick: Bool
            let wantsMissingGPS: Bool
            let textSet: Set<String>?
            let albumSet: Set<String>?
        }
        let prepRules: [PrepRule] = rules.map { r in
            let neg = (r.op == .isNotEqual || r.op == .excludes || r.op == .notWithinLast)
            let trim = r.value.trimmingCharacters(in: .whitespacesAndNewlines)
            let low = trim.lowercased()
            let dCut: Date? = {
                guard r.field == .dateAdded || r.field == .dateCaptured else { return nil }
                let comp: Calendar.Component = r.unit == .days ? .day : (r.unit == .weeks ? .weekOfYear : (r.unit == .months ? .month : .year))
                return cal.date(byAdding: comp, value: -max(1, r.amount), to: now) ?? now
            }()
            let targetInt = max(0, Int(r.value) ?? r.amount)
            let isAny = low.isEmpty || low == "ethvert" || low == "any" || low == "any album" || low == "in any album"
            let isNotIn = low == "not in any album" || low == "ikke i noget album"
            let wantsMissing = low.contains("mangler") || low.contains("missing") || low.contains("no gps")
            return PrepRule(
                rule: r, negate: neg, trimmed: trim, lowered: low, dateCut: dCut, targetInt: targetInt,
                isAnyAlbum: isAny, isNotInAnyAlbum: isNotIn, needsStackPick: low.contains("pick"),
                wantsMissingGPS: wantsMissing, textSet: textSets[r.id], albumSet: albumNameSets[r.id]
            )
        }
        let anyNeedsShortID = prepRules.contains { pr in
            switch pr.rule.field {
            case .personOrPet, .keyword, .caption, .scene, .title: return true
            default: return false
            }
        }
        let anyNeedsFilename = prepRules.contains { pr in
            switch pr.rule.field {
            case .filename, .fileType: return true
            case .photo: return pr.lowered == "raw"
            default: return false
            }
        }
        let all = PHAsset.fetchAssets(with: opts)
        var out: [PHAsset] = []
        all.enumerateObjects { a, _, _ in
            let aid = a.localIdentifier
            if let scopeIDs, !scopeIDs.contains(aid) { return }
            let shortID = anyNeedsShortID ? String(aid.prefix(36)).uppercased() : ""
            let lowerFN = anyNeedsFilename ? ((a.value(forKey: "filename") as? String) ?? "").lowercased() : ""
            let ext = anyNeedsFilename ? (lowerFN as NSString).pathExtension : ""
            var sawVerdict = false
            var matched = matchAll
            for pr in prepRules {
                let r = pr.rule
                let verdict: Bool
                switch r.field {
                case .personOrPet, .keyword, .caption, .scene, .title:
                    if r.field != .title && pr.trimmed.isEmpty { continue }
                    let hit = (pr.textSet?.contains(aid) ?? false) || (pr.textSet?.contains(shortID) ?? false)
                    verdict = pr.negate ? !hit : hit
                case .album:
                    if pr.isAnyAlbum {
                        let isIn = notInAlbum.map { !$0.contains(aid) } ?? inAnyAlbum.contains(aid)
                        verdict = pr.negate ? !isIn : isIn
                    } else if pr.isNotInAnyAlbum {
                        let isNotIn = notInAlbum?.contains(aid) ?? !inAnyAlbum.contains(aid)
                        verdict = pr.negate ? !isNotIn : isNotIn
                    } else {
                        let hit = pr.albumSet?.contains(aid) ?? false
                        verdict = pr.negate ? !hit : hit
                    }
                case .filename:
                    let hit = pr.lowered.isEmpty ? !lowerFN.isEmpty : lowerFN.contains(pr.lowered)
                    verdict = pr.negate ? !hit : hit
                case .stack:
                    let hit = pr.needsStackPick ? stackPickIDs.contains(aid) : stackedIDs.contains(aid)
                    verdict = pr.negate ? !hit : hit
                case .dateAdded, .dateCaptured:
                    guard let d = (r.field == .dateAdded) ? (a.modificationDate ?? a.creationDate) : a.creationDate,
                          let cut = pr.dateCut else { verdict = false; break }
                    let hit = d >= cut
                    verdict = pr.negate ? !hit : hit
                case .rating:
                    let rv = ratingsSnap[aid] ?? (a.isFavorite ? 5 : 0)
                    if r.op == .atMost { verdict = rv <= pr.targetInt }
                    else if r.op == .isEqual { verdict = rv == pr.targetInt }
                    else { verdict = rv >= pr.targetInt }
                case .gps:
                    let has = a.location != nil
                    let hit = pr.wantsMissingGPS ? !has : has
                    verdict = pr.negate ? !hit : hit
                case .orientation:
                    let v = pr.lowered
                    let hit = (v.contains("portrait") || v.contains("vertical")) ? (a.pixelHeight > a.pixelWidth)
                        : ((v.contains("landscape") || v.contains("horizontal")) ? (a.pixelWidth > a.pixelHeight) : (a.pixelWidth == a.pixelHeight))
                    verdict = pr.negate ? !hit : hit
                case .fileType:
                    let v = pr.lowered
                    let hit: Bool
                    if v.contains("video") { hit = a.mediaType == .video }
                    else if rawExts.contains(ext) { hit = v.contains("raw") }
                    else if a.mediaType == .video { hit = false }
                    else {
                        hit = (!ext.isEmpty && v.contains(ext))
                            || (v.contains("jpeg") && (ext == "jpg" || ext == "jpeg"))
                            || (v.contains("heic") && (ext == "heic" || ext == "heif"))
                            || (v.contains("tiff") && (ext == "tif" || ext == "tiff"))
                    }
                    verdict = pr.negate ? !hit : hit
                case .resolution:
                    let mp = Double(a.pixelWidth * a.pixelHeight) / 1_000_000.0
                    let target = Double(max(0, r.amount))
                    let hit: Bool
                    if r.op == .atMost { hit = mp <= target }
                    else if r.op == .isEqual { hit = Int(mp.rounded()) == max(0, r.amount) }
                    else { hit = mp >= target }
                    verdict = pr.negate ? !hit : hit
                default:
                    verdict = LibraryStore.assetMatchesRule(r, asset: a, sidecars: sidecars, ratings: ratingsSnap)
                }
                sawVerdict = true
                if matchAll {
                    if !verdict { matched = false; break }
                } else {
                    if verdict { matched = true; break }
                }
            }
            if sawVerdict && matched { out.append(a) }
        }
        let ms = Int((CFAbsoluteTimeGetCurrent() - t0) * 1000)
        NSLog("[DAM] evaluateSmartRules rules=\(rules.count) matchAll=\(matchAll) count=\(out.count) took=\(ms)ms")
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
        statusText = "Updated smart album: \(clean)"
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
            let pv = r.value.lowercased()
            let needsSidecarLoad: Bool = {
                switch pv {
                case "rotated", "cropped", "straightened", "black & white", "black and white", "bw",
                     "has ai masks", "ai masks", "has retouch", "retouch", "cleanup",
                     "ai denoised", "ai denoise", "denoised":
                    return true
                default:
                    return false
                }
            }()
            let sidecar = (needsSidecarLoad && sidecars.contains(safeFile)) ? SidecarFileStore.load(aid) : nil
            let flag: Bool = {
                switch r.value.lowercased() {
                case "favorite", "favorit": return a.isFavorite
                case "edited", "redigeret": return a.hasAdjustments || sidecars.contains(safeFile)
                case "unedited", "not edited", "uredigeret": return !(a.hasAdjustments || sidecars.contains(safeFile))
                case "hidden", "skjult": return a.isHidden
                case "raw": return rawExts.contains(ext) || PHAssetResource.assetResources(for: a).contains(where: { rawExts.contains(($0.originalFilename as NSString).pathExtension.lowercased()) })
                case "hdr": return a.mediaSubtypes.contains(.photoHDR)
                case "live photo": return a.mediaSubtypes.contains(.photoLive)
                case "portrait", "portræt": return a.mediaSubtypes.contains(.photoDepthEffect)
                case "screenshot", "skærmbillede": return a.mediaSubtypes.contains(.photoScreenshot)
                case "video": return a.mediaType == .video
                case "photo", "image", "billede": return a.mediaType == .image
                case "panorama": return a.mediaSubtypes.contains(.photoPanorama)
                case "burst", "billedserie": return a.representsBurst
                case "rotated": if let s = sidecar { return abs(s.straightenAngle) > 0.1 || s.flipH || s.videoRotation != 0 } ; return false
                case "cropped": if let s = sidecar { return s.cropX > 0.001 || s.cropY > 0.001 || s.cropW < 0.999 || s.cropH < 0.999 || s.cropZoom > 1.001 } ; return false
                case "straightened": if let s = sidecar { return abs(s.straightenAngle) > 0.1 } ; return false
                case "black & white", "black and white", "bw": if let s = sidecar { return s.bwEnabled } ; return false
                case "has ai masks", "ai masks": if let s = sidecar { return !s.aiMasks.isEmpty } ; return false
                case "has retouch", "retouch", "cleanup": if let s = sidecar { return !s.spots.isEmpty || !s.strokes.isEmpty } ; return false
                case "ai denoised", "ai denoise", "denoised": return AIDenoiseDetector.isAIDenoised(assetID: aid, sidecar: sidecar)
                case "stacked", "in stack": return LibraryStore.shared?.stackForAsset(aid) != nil
                case "stack pick": return LibraryStore.shared?.stackForAsset(aid)?.pickID == aid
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
            // The smart-album sheet stores the chosen star count in `value`; older rules
            // may only have `amount`. Prefer value so pickers and evaluation always agree.
            let target = max(0, Int(r.value) ?? r.amount)
            if r.op == .atMost { return rv <= target }
            if r.op == .isEqual { return rv == target }
            return rv >= target
        case .album:
            let ids = ApplePhotosKeywordReader.assetsNotInAnyAlbumIDs() ?? []
            let notIn = ids.contains(aid)
            let raw = r.value.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
            let wantsNotIn = raw.contains("not in any album") || raw.contains("ikke i noget album")
            if wantsNotIn { return wrap(notIn) }
            let wantsIn = raw == "any album" || raw == "ethvert" || raw == "any" || raw.contains("ethvert album") || raw == "in any album"
            if wantsIn { return wrap(!notIn) }
            // specific album name match
            let name = raw
            if name.isEmpty { return wrap(!notIn) }
            let inNamed = LibraryStore.isAssetInAlbumNameStatic(aid, albumName: name)
            return wrap(inNamed)
        case .gps:
            let has = a.location != nil
            let wantsMissing = r.value.lowercased().contains("mangler") || r.value.lowercased().contains("missing") || r.value.lowercased().contains("no gps")
            return wrap(wantsMissing ? !has : has)
        case .orientation:
            let v = r.value.lowercased()
            let isPortrait = a.pixelHeight > a.pixelWidth
            let isLandscape = a.pixelWidth > a.pixelHeight
            let isSquare = a.pixelWidth == a.pixelHeight
            let hit = (v.contains("portrait") || v.contains("vertical")) ? isPortrait : ((v.contains("landscape") || v.contains("horizontal")) ? isLandscape : isSquare)
            return wrap(hit)
        case .fileType:
            let v = r.value.lowercased()
            let hit: Bool
            if v.contains("video") {
                hit = a.mediaType == .video
            } else if rawExts.contains(ext) {
                hit = v.contains("raw")
            } else if a.mediaType == .video {
                hit = false
            } else {
                hit = (!ext.isEmpty && v.contains(ext))
                    || (v.contains("jpeg") && (ext=="jpg"||ext=="jpeg"))
                    || (v.contains("heic") && (ext=="heic"||ext=="heif"))
                    || (v.contains("tiff") && (ext=="tif"||ext=="tiff"))
            }
            return wrap(hit)
        case .resolution:
            let mp = Double(a.pixelWidth * a.pixelHeight) / 1_000_000.0
            if r.op == .atMost { return wrap(mp <= Double(max(0, r.amount))) }
            if r.op == .isEqual { return wrap(Int(mp.rounded()) == max(0, r.amount)) }
            return wrap(mp >= Double(max(0, r.amount)))
        case .editState:
            let sidecar = sidecars.contains(safeFile) ? SidecarFileStore.load(aid) : nil
            let v = r.value.lowercased()
            let hit: Bool
            if v.contains("rotat") { hit = sidecar.map { abs($0.straightenAngle) > 0.1 || $0.flipH || $0.videoRotation != 0 } ?? false }
            else if v.contains("crop") { hit = sidecar.map { $0.cropX > 0.001 || $0.cropY > 0.001 || $0.cropW < 0.999 || $0.cropH < 0.999 || $0.cropZoom > 1.001 } ?? false }
            else if v.contains("straight") { hit = sidecar.map { abs($0.straightenAngle) > 0.1 } ?? false }
            else if v.contains("black") { hit = sidecar.map { $0.bwEnabled } ?? false }
            else if v.contains("mask") { hit = sidecar.map { !$0.aiMasks.isEmpty } ?? false }
            else if v.contains("retouch") || v.contains("cleanup") || v.contains("spot") { hit = sidecar.map { !$0.spots.isEmpty || !$0.strokes.isEmpty } ?? false }
            else if v.contains("denoise") { hit = AIDenoiseDetector.isAIDenoised(assetID: aid, sidecar: sidecar) }
            else { hit = a.hasAdjustments || sidecars.contains(safeFile) }
            return wrap(hit)
        case .stack:
            let inStack = LibraryStore.shared?.stackForAsset(aid) != nil
            let isPick = LibraryStore.shared?.stackForAsset(aid)?.pickID == aid
            let v = r.value.lowercased()
            if v.contains("pick") { return wrap(isPick) }
            return wrap(inStack)
        case .title:
            let title = ApplePhotosKeywordReader.allAssetTitlesByUUID()[String(aid.prefix(36)).uppercased()] ?? ""
            let v = r.value.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
            if v.isEmpty { return wrap(!title.isEmpty) }
            let hit = title.lowercased().contains(v)
            return wrap(hit)
        case .filename:
            let name = ((a.value(forKey: "filename") as? String) ?? fn).lowercased()
            let v = r.value.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
            if v.isEmpty { return wrap(!name.isEmpty) }
            return wrap(name.contains(v))
        case .personOrPet, .keyword, .caption, .scene:
            // These need one query per rule, not per asset; the caller supplies the precomputed set.
            return true
        }
    }

    func createCustomSmartAlbum(title: String, criterion: SmartCriterion, keyword: String? = nil, parentFolderID: String? = nil) {
        let clean = title.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !clean.isEmpty else { return }
        var list = loadCustomSmartAlbums()
        let kw = (keyword ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
        let item = CustomSmartAlbum(title: clean, criterion: criterion, parentFolderID: parentFolderID, keyword: kw.isEmpty ? nil : kw)
        list.append(item)
        saveCustomSmartAlbums(list)
        // Re-read what actually landed on disk: if the write failed, the album must not appear
        // to have been created.
        guard loadCustomSmartAlbums().contains(where: { $0.id == item.id }) else {
            statusText = "Could not save smart album '\(clean)' — see the error below"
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

    func allAlbumNamesForSmartRules() -> [String] {
        var names: [String] = []
        let cols = PHAssetCollection.fetchAssetCollections(with: .album, subtype: .any, options: nil)
        cols.enumerateObjects { col, _, _ in
            let t = (col.localizedTitle ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
            if !t.isEmpty { names.append(t) }
        }
        return Array(Set(names)).sorted { $0.localizedCaseInsensitiveCompare($1) == .orderedAscending }
    }

    nonisolated static func isAssetInAlbumNameStatic(_ assetID: String, albumName: String) -> Bool {
        let q = albumName.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        guard !q.isEmpty else { return false }
        let cols = PHAssetCollection.fetchAssetCollections(with: .album, subtype: .any, options: nil)
        var found = false
        cols.enumerateObjects { col, _, stop in
            let t = (col.localizedTitle ?? "").lowercased()
            guard t.contains(q) else { return }
            let res = PHAsset.fetchAssets(in: col, options: nil)
            res.enumerateObjects { a, _, stop2 in
                if a.localIdentifier == assetID { found = true; stop.pointee = true; stop2.pointee = true }
            }
        }
        return found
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

            var matchedIDs: [String] = []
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
                if matched { matchedIDs.append(a.localIdentifier) }
            }
            let scenes = ApplePhotosKeywordReader.sceneIdentifiers(forAssets: matchedIDs)
            for id in matchedIDs {
                for sceneID in scenes[id] ?? [] { hits[sceneID, default: 0] += 1 }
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
                    : "'\(clean)' learned: \(keep.count) scene IDs from \(assets.count) photos"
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
        var list = loadCustomSmartAlbums()
        list.removeAll { $0.id == id }
        saveCustomSmartAlbums(list)
        invalidateAlbumCache(for: id)
        if selectedAlbumID == id { selectedAlbumID = "ALL_PHOTOS" }
        loadAlbums()
        statusText = "Deleted Smart Album"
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
        panel.title = "Import Photos or Folders into Lorenzen Photo Library"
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

        let modalResp = withExtendedLifetime(handler) { panel.runModal() }
        guard modalResp == .OK else { return }
        let selIdx = popup.indexOfSelectedItem
        if selIdx == 1 {
            let title = nameField.stringValue.trimmingCharacters(in: .whitespacesAndNewlines)
            if !title.isEmpty {
                PHPhotoLibrary.shared().performChanges({
                    _ = PHAssetCollectionChangeRequest.creationRequestForAssetCollection(withTitle: title)
                }) { ok, err in
                    // Resolve the real album ID after PhotoKit commits; a placeholder ID is not
                    // reliable for subsequent fetchAssetCollections(withLocalIdentifiers:) calls.
                    var createdID: String?
                    if ok {
                        let cols = PHAssetCollection.fetchAssetCollections(with: .album, subtype: .any, options: nil)
                        cols.enumerateObjects { col, _, stop in
                            if col.localizedTitle == title { createdID = col.localIdentifier; stop.pointee = true }
                        }
                    }
                    DispatchQueue.main.async {
                        if ok, createdID == nil { self.statusText = "Album created but could not be resolved; imported to All Photos" }
                        if !ok { self.statusText = "Album error: \(err?.localizedDescription ?? "")" }
                        self.loadAlbums()
                        self.importURLs(panel.urls, targetCollectionID: createdID)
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
        moveCollections(sourceIDs: [sourceID], toFolderID: targetFolderID)
    }

    func moveCollections(sourceIDs: [String], toFolderID targetFolderID: String?) {
        let excluded: Set<String> = ["ALL_PHOTOS", "RECENTLY_DELETED", "ROOT_FOLDERS", "COLLECTIONS_HOME"]
        let uniqueIDs = Array(Set(sourceIDs)).filter { id in
            !id.isEmpty && id != targetFolderID && !excluded.contains(id)
        }
        guard !uniqueIDs.isEmpty else { return }

        let smartIDs = uniqueIDs.filter { $0.hasPrefix("SMART_") }
        var movedSmartCount = 0
        if !smartIDs.isEmpty {
            let smartSet = Set(smartIDs)
            var list = loadCustomSmartAlbums()
            for idx in list.indices where smartSet.contains(list[idx].id) {
                list[idx].parentFolderID = targetFolderID
                movedSmartCount += 1
            }
            if movedSmartCount > 0 {
                saveCustomSmartAlbums(list)
                loadAlbums()
            }
        }

        let photoKitIDs = uniqueIDs.filter { !$0.hasPrefix("SMART_") }
        guard !photoKitIDs.isEmpty else {
            if movedSmartCount > 0 { statusText = "Moved \(movedSmartCount) Smart Album(s)" }
            return
        }

        func findParent(of target: String, in nodes: [SidebarNode]) -> String? {
            for n in nodes where n.isFolder {
                if let kids = n.children {
                    if kids.contains(where: { $0.id == target }) { return n.id }
                    if let sub = findParent(of: target, in: kids) { return sub }
                }
            }
            return nil
        }

        func isDescendant(_ candidateID: String?, of folderID: String) -> Bool {
            guard let candidateID else { return false }
            var current: String? = candidateID
            while let cur = current {
                if cur == folderID { return true }
                current = findParent(of: cur, in: albumTree)
            }
            return false
        }

        let targetFolder: PHCollectionList? = targetFolderID.flatMap {
            PHCollectionList.fetchCollectionLists(withLocalIdentifiers: [$0], options: nil).firstObject
        }

        let fetchedAlbums = PHAssetCollection.fetchAssetCollections(withLocalIdentifiers: photoKitIDs, options: nil)
        let fetchedFolders = PHCollectionList.fetchCollectionLists(withLocalIdentifiers: photoKitIDs, options: nil)

        var byID: [String: PHCollection] = [:]
        fetchedAlbums.enumerateObjects { col, _, _ in byID[col.localIdentifier] = col }
        fetchedFolders.enumerateObjects { col, _, _ in byID[col.localIdentifier] = col }

        var removalsByParent: [String?: [PHCollection]] = [:]
        var toAdd: [PHCollection] = []

        for id in photoKitIDs {
            guard let child = byID[id] else { continue }
            if child is PHCollectionList, isDescendant(targetFolderID, of: id) { continue }
            let oldParentID = findParent(of: id, in: albumTree)
            guard oldParentID != targetFolderID else { continue }
            removalsByParent[oldParentID, default: []].append(child)
            toAdd.append(child)
        }

        guard !toAdd.isEmpty else {
            if movedSmartCount > 0 { statusText = "Moved \(movedSmartCount) Smart Album(s)" }
            return
        }

        PHPhotoLibrary.shared().performChanges({
            let top = PHCollectionList.fetchTopLevelUserCollections(with: nil)
            var topReq: PHCollectionListChangeRequest?
            var folderReqs: [String: PHCollectionListChangeRequest] = [:]

            func request(for folderID: String?) -> PHCollectionListChangeRequest? {
                if let fid = folderID {
                    if let existing = folderReqs[fid] { return existing }
                    guard let folder = PHCollectionList.fetchCollectionLists(withLocalIdentifiers: [fid], options: nil).firstObject,
                          let req = PHCollectionListChangeRequest(for: folder) else { return nil }
                    folderReqs[fid] = req
                    return req
                } else {
                    if topReq == nil {
                        topReq = PHCollectionListChangeRequest(forTopLevelCollectionListUserCollections: top)
                    }
                    return topReq
                }
            }

            for (oldParentID, children) in removalsByParent {
                request(for: oldParentID)?.removeChildCollections(children as NSArray)
            }

            if let dest = targetFolder {
                let destReq = folderReqs[dest.localIdentifier] ?? PHCollectionListChangeRequest(for: dest)
                destReq?.addChildCollections(toAdd as NSArray)
            } else {
                request(for: nil)?.addChildCollections(toAdd as NSArray)
            }
        }) { ok, err in
            Task { @MainActor in
                if ok {
                    self.loadAlbums()
                    self.statusText = "Moved \(toAdd.count + movedSmartCount) item(s)!"
                } else {
                    self.statusText = "Move error: \(err?.localizedDescription ?? "Unknown")"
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
        let filters = src.autoAdjustmentFilters(options: [.enhance: true, .redEye: false])
        var evShift = 0.0, contrastVal = 1.0, satVal = 1.0, vibVal = 0.0
        var hlShift = 0.0, shShift = 0.0, brillianceVal = 0.25

        for f in filters {
            switch f.name {
            case "CIExposureAdjust":
                if let ev = f.value(forKey: kCIInputEVKey) as? Double { evShift = max(-1.5, min(1.5, ev)) }
            case "CIColorControls":
                if let c = f.value(forKey: kCIInputContrastKey) as? Double { contrastVal = max(0.85, min(1.25, c)) }
                if let s = f.value(forKey: kCIInputSaturationKey) as? Double { satVal = max(0.85, min(1.25, s)) }
            case "CIVibrance":
                if let v = f.value(forKey: "inputAmount") as? Double { vibVal = max(-0.5, min(0.5, v)) }
            case "CIHighlightShadowAdjust":
                if let h = f.value(forKey: "inputHighlightAmount") as? Double { hlShift = max(-0.65, min(0.0, h - 1.0)) }
                if let sh = f.value(forKey: "inputShadowAmount") as? Double { shShift = max(0.0, min(0.55, sh)) }
            case "CIToneCurve":
                brillianceVal = 0.35
            default: break
            }
        }

        // Blend Apple's suggestion with measured stats from this frame. Monochrome sources
        // (e.g. a B&W edit made in Apple Photos) keep saturation and white balance untouched.
        if let st = Self.measureToneStats(src, context: self.ciContext) {
            let measuredEV = max(-0.60, min(0.60, (0.52 - st.mean) * 1.1))
            evShift = max(-1.25, min(1.25, evShift * 0.5 + measuredEV))
            shShift = max(shShift, min(0.45, max(0.0, (0.18 - st.p01) * 1.6)))
            if st.shadowClip > 0.02 { shShift = max(shShift, min(0.50, st.shadowClip * 2.0)) }
            if st.highlightClip > 0.005 {
                hlShift = max(-0.55, min(0.0, hlShift - min(0.35, st.highlightClip * 3.0)))
            } else if st.p99 < 0.78 {
                brillianceVal = max(brillianceVal, 0.30)
            }
            if st.saturation < 0.02 {
                satVal = 1.0
                vibVal = 0.0
            } else {
                if st.saturation < 0.22 {
                    satVal = min(1.18, satVal + (0.22 - st.saturation) * 0.8)
                    vibVal = min(0.25, vibVal + 0.08)
                } else if st.saturation > 0.72 {
                    satVal = max(0.90, satVal - (st.saturation - 0.72) * 0.3)
                }
                if abs(st.castX) > 0.08 {
                    let kelvin = max(5200.0, min(7800.0, 6500.0 + st.castX * 80.0))
                    recipe.warmth = kelvin.rounded()
                    recipe.gc.white_balance.mode = "custom"
                    recipe.gc.white_balance.temperature = (5500.0 + (kelvin - 6500.0)).rounded()
                    recipe.gc.white_balance.tint = 0.0
                }
                if abs(st.castY) > 0.06 {
                    recipe.tint = max(-30.0, min(30.0, -st.castY * 25.0)).rounded()
                    recipe.gc.white_balance.mode = "custom"
                    if recipe.gc.white_balance.temperature == nil {
                        recipe.gc.white_balance.temperature = (5500.0 + (recipe.warmth - 6500.0)).rounded()
                    }
                    recipe.gc.white_balance.tint = max(-0.05, min(0.05, recipe.tint / 1000.0))
                }
            }
        }

        recipe.gc.light.enabled = true
        recipe.gc.light.exposure = (evShift * 100).rounded() / 100
        recipe.gc.light.tone.contrast = (contrastVal * 100).rounded() / 100
        recipe.gc.light.tone.highlights = (hlShift * 100).rounded() / 100
        recipe.gc.light.tone.shadows = (shShift * 100).rounded() / 100
        recipe.gc.light.tone.whites = (brillianceVal * 100).rounded() / 100
        recipe.gc.color.enabled = true
        recipe.gc.color.saturation = ((satVal - 1.0) * 100).rounded() / 100
        recipe.gc.color.vibrance = (vibVal * 100).rounded() / 100

        renderPreviewThenFinal()
        statusText = String(format: "Auto Enhanced (EV %+.2f, Whites %+.2f)", recipe.gc.light.exposure, recipe.gc.light.tone.whites)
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
        guard id != "ALL_PHOTOS", id != "RECENTLY_DELETED" else { return }

        if id.hasPrefix("SMART_") {
            deleteCustomSmartAlbum(id: id)
            return
        }

        if let album = PHAssetCollection.fetchAssetCollections(withLocalIdentifiers: [id], options: nil).firstObject {
            PHPhotoLibrary.shared().performChanges({
                PHAssetCollectionChangeRequest.deleteAssetCollections([album] as NSFastEnumeration)
            }) { ok, err in
                Task { @MainActor in
                    if ok {
                        LibraryStore.cachedInAnyAlbumIDs = nil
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
                        LibraryStore.cachedInAnyAlbumIDs = nil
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
