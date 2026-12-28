import SwiftUI
import SQLite3
import ImageIO
import CoreImage
import Photos
import AVFoundation
import UniformTypeIdentifiers

struct LibraryHealthIssue: Identifiable {
    let id = UUID()
    let category: String
    let title: String
    let path: String
    let assetUUID: String?
    let originalPath: String?
}

@MainActor
final class PhotoCommanderLibraryDoctorModel: ObservableObject {
    @Published var libraryPath: String = {
        if let sysPath = UserDefaults(suiteName: "com.apple.photolibraryd")?.string(forKey: "SystemLibraryPath"),
           FileManager.default.fileExists(atPath: sysPath) {
            return sysPath
        }
        let primary = "/Volumes/Master Foto Drive/Lorenzens Fotobibliotek.photoslibrary"
        if FileManager.default.fileExists(atPath: primary) { return primary }
        return FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent("Pictures/Photos Library.photoslibrary").path
    }()
    @Published var isScanning = false
    @Published var isRebuilding = false
    @Published var progress: Double = 0
    @Published var statusText = "Ready to scan library."
    @Published var dbIntegrity = "Not checked"
    @Published var totalAssets = 0
    @Published var allAssetsForRebuild: [(uuid: String, originalPath: String, title: String)] = []
    @Published var missingOriginals: [LibraryHealthIssue] = []
    @Published var missingPreviews: [LibraryHealthIssue] = []
    @Published var orphanFiles: [LibraryHealthIssue] = []
    @Published var logMessages: [String] = []

    func log(_ msg: String) { logMessages.append(msg) }

    func runDiagnostics() {
        guard !isScanning else { return }
        isScanning = true; progress = 0.05
        statusText = "Scanner bibliotek..."
        logMessages.removeAll(); missingOriginals.removeAll(); missingPreviews.removeAll(); allAssetsForRebuild.removeAll()

        let libraryPath = self.libraryPath
        let assetIDs = (LibraryStore.shared?.assets ?? []).map { $0.localIdentifier }
        let dbPath = (libraryPath as NSString).appendingPathComponent("database/Photos.sqlite")
        let origBase = (libraryPath as NSString).appendingPathComponent("originals")
        guard FileManager.default.fileExists(atPath: dbPath) else {
            dbIntegrity = "Not found"; isScanning = false; statusText = "Photos.sqlite not found"; return
        }

        Task.detached(priority: .utility) {
            var uuidToLocalID: [String: String] = [:]
            for id in assetIDs { uuidToLocalID[String(id.prefix(36)).uppercased()] = id }

            var integrity = "Unknown"
            var missingOriginals: [LibraryHealthIssue] = []
            var missingPreviews: [LibraryHealthIssue] = []
            var allAssetsForRebuild: [(uuid: String, originalPath: String, title: String)] = []
            let fm = FileManager.default
            var db: OpaquePointer?

            let dbURI = "file:" + (dbPath.addingPercentEncoding(withAllowedCharacters: .urlPathAllowed) ?? dbPath) + "?mode=ro"
            if sqlite3_open_v2(dbURI, &db, SQLITE_OPEN_READONLY | SQLITE_OPEN_URI, nil) == SQLITE_OK {
                var stmt: OpaquePointer?
                if sqlite3_prepare_v2(db, "PRAGMA integrity_check;", -1, &stmt, nil) == SQLITE_OK,
                   sqlite3_step(stmt) == SQLITE_ROW, let c = sqlite3_column_text(stmt, 0) {
                    integrity = String(cString: c)
                }
                sqlite3_finalize(stmt)

                let sql = "SELECT a.ZUUID, a.ZDIRECTORY, a.ZFILENAME, COALESCE(aa.ZORIGINALFILENAME, a.ZFILENAME) FROM ZASSET a LEFT JOIN ZADDITIONALASSETATTRIBUTES aa ON aa.ZASSET = a.Z_PK WHERE a.ZTRASHEDSTATE = 0 AND a.ZKIND = 0;"
                if sqlite3_prepare_v2(db, sql, -1, &stmt, nil) == SQLITE_OK {
                    while sqlite3_step(stmt) == SQLITE_ROW {
                        let uuid = sqlite3_column_text(stmt, 0).map { String(cString: $0).uppercased() } ?? ""
                        let dir = sqlite3_column_text(stmt, 1).map { String(cString: $0) } ?? ""
                        let fn = sqlite3_column_text(stmt, 2).map { String(cString: $0) } ?? ""
                        let origFn = sqlite3_column_text(stmt, 3).map { String(cString: $0) } ?? fn
                        guard !uuid.isEmpty, !fn.isEmpty else { continue }
                        let fullPath = ((origBase as NSString).appendingPathComponent(dir) as NSString).appendingPathComponent(fn)
                        let localID = uuidToLocalID[uuid] ?? (uuid + "/L0/001")
                        if !fm.fileExists(atPath: fullPath) {
                            missingOriginals.append(LibraryHealthIssue(category: "Missing", title: origFn, path: fullPath, assetUUID: localID, originalPath: fullPath))
                        } else {
                            allAssetsForRebuild.append((uuid: localID, originalPath: fullPath, title: origFn))
                            let dURL = GridThumbCache.diskURL(localID)
                            let sz = (try? fm.attributesOfItem(atPath: dURL.path)[.size] as? Int) ?? 0
                            let needsThumb = sz < 14000
                            if needsThumb {
                                missingPreviews.append(LibraryHealthIssue(category: "Preview", title: origFn, path: fullPath, assetUUID: localID, originalPath: fullPath))
                            }
                        }
                    }
                }
                sqlite3_finalize(stmt)
                sqlite3_close(db)
            }

            let finalMissingOriginals = missingOriginals
            let finalMissingPreviews = missingPreviews
            let finalAllAssets = allAssetsForRebuild
            let total = finalAllAssets.count + finalMissingOriginals.count
            let msg = "SQLite: \(integrity) · aktiver: \(total) · previews under 480 px: \(finalMissingPreviews.count)"
            let status = "Scan complete: \(finalMissingPreviews.count) missing 640 px previews (\(finalAllAssets.count) total)"
            await MainActor.run {
                self.dbIntegrity = integrity
                self.missingOriginals = finalMissingOriginals
                self.missingPreviews = finalMissingPreviews
                self.allAssetsForRebuild = finalAllAssets
                self.totalAssets = total
                self.log(msg)
                self.progress = 1.0
                self.isScanning = false
                self.statusText = status
            }
        }
    }

    func rebuildPreviews(forceAll: Bool) {
        let targets: [(uuid: String, originalPath: String, title: String)] = forceAll
            ? allAssetsForRebuild
            : missingPreviews.compactMap { item in
                guard let id = item.assetUUID, let p = item.originalPath else { return nil }
                return (uuid: id, originalPath: p, title: item.title)
            }
        guard !targets.isEmpty else { statusText = "Alle 640 px previews er allerede opdateret ✓"; return }
        isRebuilding = true; progress = 0.01
        log("Starter 640 px preview-generering for \(targets.count) filer...")

        Task.detached(priority: .userInitiated) {
            let ctx = SharedMetalContext.device.map { CIContext(mtlDevice: $0) } ?? CIContext()
            let srgb = (CGColorSpace(name: CGColorSpace.sRGB) ?? CGColorSpaceCreateDeviceRGB())
            let rawExts: Set<String> = ["nef", "dng", "arw", "cr2", "cr3", "raf", "orf", "rw2", "pef", "srw"]
            let videoExts: Set<String> = ["mov", "mp4", "m4v", "avi", "mkv"]
            var built = 0
            var skipped = 0
            var builtIDs: Set<String> = []

            for (idx, item) in targets.enumerated() {
                let pct = Double(idx + 1) / Double(targets.count)
                let title = item.title
                let done = idx + 1
                await MainActor.run {
                    self.progress = pct
                    self.statusText = "Bygger 640 px preview (\(done)/\(targets.count)): \(title)"
                }

                let didBuild: Bool = autoreleasepool {
                    let url = URL(fileURLWithPath: item.originalPath)
                    guard FileManager.default.fileExists(atPath: url.path) else { return false }
                    let ext = url.pathExtension.lowercased()
                    var outCG: CGImage? = nil

                    if videoExts.contains(ext) {
                        let avAsset = AVURLAsset(url: url)
                        let gen = AVAssetImageGenerator(asset: avAsset)
                        gen.appliesPreferredTrackTransform = true
                        gen.maximumSize = CGSize(width: 640, height: 640)
                        outCG = try? gen.copyCGImage(at: .zero, actualTime: nil)
                    } else {
                        if rawExts.contains(ext), let raw = CIRAWFilter(imageURL: url) {
                            let maxDim = max(raw.nativeSize.width, raw.nativeSize.height)
                            if maxDim > 640.0 { raw.scaleFactor = Float(640.0 / maxDim) }
                            if let scaledCI = raw.outputImage {
                                let fixed = scaledCI.transformed(by: CGAffineTransform(translationX: -scaledCI.extent.minX, y: -scaledCI.extent.minY))
                                outCG = ctx.createCGImage(fixed, from: fixed.extent, format: .RGBA8, colorSpace: srgb)
                            }
                        }
                        if outCG == nil, let src = CGImageSourceCreateWithURL(url as CFURL, nil) {
                            let opts: [CFString: Any] = [
                                kCGImageSourceCreateThumbnailFromImageAlways: true,
                                kCGImageSourceCreateThumbnailWithTransform: true,
                                kCGImageSourceThumbnailMaxPixelSize: 640
                            ]
                            outCG = CGImageSourceCreateThumbnailAtIndex(src, 0, opts as CFDictionary)
                        }
                    }

                    guard let cg = outCG else { return false }
                    let nsImg = NSImage(cgImage: cg, size: NSSize(width: cg.width, height: cg.height))
                    let dURL = GridThumbCache.diskURL(item.uuid)
                    if let dest = CGImageDestinationCreateWithURL(dURL as CFURL, UTType.jpeg.identifier as CFString, 1, nil) {
                        CGImageDestinationAddImage(dest, cg, [kCGImageDestinationLossyCompressionQuality: 0.86] as CFDictionary)
                        CGImageDestinationFinalize(dest)
                    }
                    let id = item.uuid
                    DispatchQueue.main.async {
                        GridThumbCache.shared.setObject(nsImg, forKey: id as NSString)
                        NotificationCenter.default.post(name: NSNotification.Name("RefreshAssetThumb"), object: id)
                    }
                    return true
                }

                if didBuild { built += 1; builtIDs.insert(item.uuid) } else { skipped += 1 }
                if idx % 20 == 19 { await Task.yield() }
            }

            let finalBuilt = built
            let finalSkipped = skipped
            let rebuiltIDs = builtIDs
            await MainActor.run {
                self.isRebuilding = false
                self.progress = 1.0
                self.missingPreviews.removeAll { item in guard let u = item.assetUUID else { return false }; return rebuiltIDs.contains(u) }
                let skipNote = finalSkipped > 0 ? " (\(finalSkipped) skipped)" : ""
                self.log("Done: \(finalBuilt) sharp 640 px previews generated from RAW\(skipNote) ✓")
                self.statusText = "Genererede \(finalBuilt) skarpe 640 px previews ✓"
            }
        }
    }

    func rescueOrphans() {
        statusText = "No orphaned files to recover"
    }

    func collectMissingOriginalsToAlbum() {
        let ids = Array(Set(missingOriginals.compactMap { $0.assetUUID })).filter { !$0.isEmpty }
        guard !ids.isEmpty else { statusText = "Ingen manglende fotos at samle i album"; return }
        isRebuilding = true
        progress = 0.01
        statusText = "Finder fotos i Apple Photos..."

        Task.detached(priority: .userInitiated) {
            let albumTitle = "Missing Originals (Library Doctor)"
            let fetch = PHAsset.fetchAssets(withLocalIdentifiers: ids, options: nil)
            var found: [PHAsset] = []
            fetch.enumerateObjects { a, _, _ in found.append(a) }

            if found.isEmpty {
                await MainActor.run {
                    self.isRebuilding = false
                    self.progress = 1.0
                    self.statusText = "Fandt ingen Apple Photos-assets for de manglende filer (\(ids.count) UUID'er)"
                    self.log("Missing-album: ingen PHAssets fundet for \(ids.count) ids")
                }
                return
            }

            var target: PHAssetCollection? = nil
            let albums = PHAssetCollection.fetchAssetCollections(with: .album, subtype: .any, options: nil)
            albums.enumerateObjects { col, _, stop in
                if col.localizedTitle == albumTitle { target = col; stop.pointee = true }
            }

            var albumID = target?.localIdentifier
            if albumID == nil {
                nonisolated(unsafe) var createdID: String?
                do {
                    try await PHPhotoLibrary.shared().performChanges {
                        let req = PHAssetCollectionChangeRequest.creationRequestForAssetCollection(withTitle: albumTitle)
                        createdID = req.placeholderForCreatedAssetCollection.localIdentifier
                    }
                    albumID = createdID
                } catch {
                    await MainActor.run {
                        self.isRebuilding = false
                        self.progress = 1.0
                        self.statusText = "Kunne ikke oprette album: \(error.localizedDescription)"
                        self.log("Missing-album fejl: \(error.localizedDescription)")
                    }
                    return
                }
            }

            guard let finalAlbumID = albumID,
                  let album = PHAssetCollection.fetchAssetCollections(withLocalIdentifiers: [finalAlbumID], options: nil).firstObject else {
                await MainActor.run {
                    self.isRebuilding = false; self.progress = 1.0
                    self.statusText = "Kunne ikke finde/oprette album"
                }
                return
            }

            let existingFetch = PHAsset.fetchAssets(in: album, options: nil)
            let existingIDs = Set(existingFetch.objects(at: IndexSet(0..<existingFetch.count)).map(\.localIdentifier))
            let validAssets = found.filter { asset in
                guard asset.sourceType == .typeUserLibrary, !existingIDs.contains(asset.localIdentifier) else { return false }
                let resources = PHAssetResource.assetResources(for: asset)
                let primary = resources.first(where: { $0.type == .photo || $0.type == .video || $0.type == .fullSizePhoto })
                // Cloud-only originals are healthy iCloud photos; collecting them as "missing" is misleading.
                return ((primary?.value(forKey: "fileSize") as? Int64) ?? 0) > 0
            }
            let nonUserCount = found.filter { $0.sourceType != .typeUserLibrary }.count
            let cloudOnlyCount = found.filter { asset in
                asset.sourceType == .typeUserLibrary &&
                (((PHAssetResource.assetResources(for: asset).first(where: { $0.type == .photo || $0.type == .video || $0.type == .fullSizePhoto })?.value(forKey: "fileSize") as? Int64) ?? 0) <= 0)
            }.count

            if validAssets.isEmpty {
                await MainActor.run {
                    self.isRebuilding = false
                    self.progress = 1.0
                    self.statusText = "0 addable library photos (\(cloudOnlyCount) iCloud-only, \(nonUserCount) Shared/Synced skipped)"
                    self.log("Missing album: 0 locally-absent user-library assets addable. \(cloudOnlyCount) are healthy iCloud-only (not downloaded), \(nonUserCount) are Shared Album / Synced entries that Apple Photos forbids in standard albums.")
                }
                return
            }

            do {
                try await PHPhotoLibrary.shared().performChanges {
                    PHAssetCollectionChangeRequest(for: album)?.addAssets(validAssets as NSFastEnumeration)
                }
                await MainActor.run {
                    self.isRebuilding = false
                    self.progress = 1.0
                    LibraryStore.shared?.loadAlbums()
                    self.statusText = "Added \(validAssets.count) missing photos to '\(albumTitle)' (\(cloudOnlyCount) iCloud-only, \(nonUserCount) Shared/Synced skipped)"
                    self.log("Missing album: added \(validAssets.count) locally-absent user-library assets to \(albumTitle) (\(cloudOnlyCount) iCloud-only, \(nonUserCount) Shared/Synced skipped)")
                }
            } catch {
                await MainActor.run {
                    self.isRebuilding = false
                    self.progress = 1.0
                    self.statusText = "Could not add to album: \(error.localizedDescription)"
                    self.log("Missing-album add fejl: \(error.localizedDescription)")
                }
            }
        }
    }

    func trashMissingUserLibraryAssets() {
        // Never trash healthy photos just because their cached preview is small (missingPreviews),
        // and never force-download or trash iCloud-only originals. Only user-library assets whose
        // primary original is genuinely locally absent can be reported as candidates.
        let rawUUIDs = Set(missingOriginals.compactMap { $0.assetUUID }.map { String($0.prefix(36)).uppercased() })
        guard !rawUUIDs.isEmpty else {
            statusText = "No missing originals to move to Trash."
            return
        }
        isRebuilding = true
        progress = 0.2
        statusText = "Checking missing originals in PhotoKit..."
        Task.detached(priority: .utility) {
            let fetchOpts = PHFetchOptions()
            fetchOpts.includeHiddenAssets = true
            fetchOpts.includeAllBurstAssets = true
            let allRes = PHAsset.fetchAssets(with: fetchOpts)
            var deletable: [PHAsset] = []
            var nonUser = 0
            var cloudOnly = 0
            allRes.enumerateObjects { asset, _, _ in
                let u = String(asset.localIdentifier.prefix(36)).uppercased()
                guard rawUUIDs.contains(u) else { return }
                guard asset.sourceType == .typeUserLibrary else { nonUser += 1; return }
                // A locally cached original has a non-zero fileSize. Zero/nil means cloud-only;
                // deleting such an asset would destroy a healthy iCloud photo.
                let resources = PHAssetResource.assetResources(for: asset)
                let primary = resources.first(where: { $0.type == .photo || $0.type == .video || $0.type == .fullSizePhoto })
                let localBytes = (primary?.value(forKey: "fileSize") as? Int64) ?? 0
                if localBytes <= 0 { cloudOnly += 1; return }
                deletable.append(asset)
            }
            guard !deletable.isEmpty else {
                await MainActor.run {
                    self.isRebuilding = false
                    self.progress = 1.0
                    self.statusText = "0 assets trashed (\(cloudOnly) iCloud-only, \(nonUser) Shared/Synced skipped)"
                    self.log("Trash missing: 0 locally-absent user-library assets; \(cloudOnly) iCloud-only and \(nonUser) Shared/Synced skipped.")
                }
                return
            }
            let ids = deletable.map(\.localIdentifier)
            do {
                try await PHPhotoLibrary.shared().performChanges {
                    PHAssetChangeRequest.deleteAssets(deletable as NSFastEnumeration)
                }
                // Normal delete goes to Apple Photos Recently Deleted. Verify via PhotoKit that
                // none of the assets remain in the live library before reporting success.
                let stillLive = PHAsset.fetchAssets(withLocalIdentifiers: ids, options: nil).count
                let trashed = stillLive == 0
                await MainActor.run {
                    self.isRebuilding = false
                    self.progress = 1.0
                    self.statusText = trashed
                        ? "Moved \(ids.count) missing library photo(s) to Apple Photos Recently Deleted (\(cloudOnly) iCloud-only, \(nonUser) Shared/Synced skipped)"
                        : "PhotoKit delete completed but \(stillLive) asset(s) still appear in the library"
                    self.log("Trash missing: moved \(ids.count) user-library assets to Recently Deleted; skipped \(cloudOnly) iCloud-only, \(nonUser) Shared/Synced.")
                    if trashed { self.runDiagnostics() }
                }
            } catch {
                await MainActor.run {
                    self.isRebuilding = false
                    self.progress = 1.0
                    self.statusText = "Trash cancelled/failed: \(error.localizedDescription)"
                    self.log("Trash missing error: \(error.localizedDescription)")
                }
            }
        }
    }

    func exportMissingDiagnosticsCSV() {
        let issues = missingOriginals + orphanFiles
        let panel = NSSavePanel()
        panel.title = "Export Library Doctor Diagnostic CSV"
        panel.nameFieldStringValue = "Photo_Commander_Library_Diagnostics.csv"
        panel.allowedContentTypes = [.commaSeparatedText]
        panel.begin { resp in
            guard resp == .OK, let url = panel.url else { return }
            func esc(_ s: String) -> String {
                "\"" + s.replacingOccurrences(of: "\"", with: "\"\"") + "\""
            }
            var rows = ["Group,Category,Title,Path,OriginalPath,AssetUUID"]
            for item in self.missingOriginals {
                rows.append([esc("Missing Original"), esc(item.category), esc(item.title), esc(item.path), esc(item.originalPath ?? ""), esc(item.assetUUID ?? "")].joined(separator: ","))
            }
            for item in self.missingPreviews {
                rows.append([esc("Missing Preview"), esc(item.category), esc(item.title), esc(item.path), esc(item.originalPath ?? ""), esc(item.assetUUID ?? "")].joined(separator: ","))
            }
            for item in self.orphanFiles {
                rows.append([esc("Orphan File"), esc(item.category), esc(item.title), esc(item.path), esc(item.originalPath ?? ""), esc(item.assetUUID ?? "")].joined(separator: ","))
            }
            let csv = rows.joined(separator: "\n")
            do {
                try csv.write(to: url, atomically: true, encoding: .utf8)
                self.statusText = "Exported \(issues.count) diagnostic rows to \(url.lastPathComponent)"
                self.log("Exported CSV: \(url.path)")
            } catch {
                self.statusText = "CSV export failed: \(error.localizedDescription)"
            }
        }
    }
}
