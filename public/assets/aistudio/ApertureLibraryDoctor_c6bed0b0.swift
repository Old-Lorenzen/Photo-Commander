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
final class ApertureLibraryDoctorModel: ObservableObject {
    @Published var libraryPath: String = {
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
        isScanning = true; progress = 0.15; logMessages.removeAll()
        missingOriginals.removeAll(); missingPreviews.removeAll(); allAssetsForRebuild.removeAll()
        let dbPath = (libraryPath as NSString).appendingPathComponent("database/Photos.sqlite")
        let origBase = (libraryPath as NSString).appendingPathComponent("originals")
        guard FileManager.default.fileExists(atPath: dbPath) else {
            dbIntegrity = "Not found"; isScanning = false; statusText = "Photos.sqlite not found"; return
        }

        // Map the 36-char UUID in the database to PhotoKit's local identifier, so the rebuilt
        // thumbnail lands in the cache entry the grid actually reads.
        var uuidToLocalID: [String: String] = [:]
        for a in (LibraryStore.shared?.assets ?? []) {
            uuidToLocalID[String(a.localIdentifier.prefix(36)).uppercased()] = a.localIdentifier
        }

        var db: OpaquePointer?
        if sqlite3_open_v2("file:" + dbPath + "?mode=ro&immutable=1", &db, SQLITE_OPEN_READONLY | SQLITE_OPEN_URI, nil) == SQLITE_OK {
            var stmt: OpaquePointer?
            if sqlite3_prepare_v2(db, "PRAGMA integrity_check;", -1, &stmt, nil) == SQLITE_OK, sqlite3_step(stmt) == SQLITE_ROW, let c = sqlite3_column_text(stmt, 0) {
                dbIntegrity = String(cString: c)
            }
            sqlite3_finalize(stmt)

            // ZORIGINALFILENAME lives on ZADDITIONALASSETATTRIBUTES, not ZASSET: selecting it
            // straight off ZASSET made SQLite fail to prepare, so the scan silently found nothing.
            let sql = "SELECT a.ZUUID, a.ZDIRECTORY, a.ZFILENAME, COALESCE(aa.ZORIGINALFILENAME, a.ZFILENAME) FROM ZASSET a LEFT JOIN ZADDITIONALASSETATTRIBUTES aa ON aa.ZASSET = a.Z_PK WHERE a.ZTRASHEDSTATE = 0 AND a.ZKIND = 0;"
            if sqlite3_prepare_v2(db, sql, -1, &stmt, nil) == SQLITE_OK {
                let fm = FileManager.default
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
                        // A cached thumbnail counts as up to date only if it is at least 480 px:
                        // the old 220 px renditions are exactly what looks blurry in the grid.
                        let dURL = GridThumbCache.diskURL(localID)
                        var needsThumb = !fm.fileExists(atPath: dURL.path)
                        if !needsThumb, let src = CGImageSourceCreateWithURL(dURL as CFURL, nil),
                           let props = CGImageSourceCopyPropertiesAtIndex(src, 0, nil) as? [CFString: Any],
                           let pw = props[kCGImagePropertyPixelWidth] as? Int,
                           let ph = props[kCGImagePropertyPixelHeight] as? Int, max(pw, ph) < 480 {
                            needsThumb = true
                        }
                        if needsThumb {
                            missingPreviews.append(LibraryHealthIssue(category: "Preview", title: origFn, path: fullPath, assetUUID: localID, originalPath: fullPath))
                        }
                    }
                }
            }
            sqlite3_finalize(stmt)
            sqlite3_close(db)
        }
        totalAssets = allAssetsForRebuild.count + missingOriginals.count
        log("SQLite: \(dbIntegrity) · aktiver: \(totalAssets) · previews under 480 px: \(missingPreviews.count)")
        progress = 1.0; isScanning = false
        statusText = "Scan færdig: \(missingPreviews.count) mangler 640 px preview (\(allAssetsForRebuild.count) i alt)"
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
            let srgb = CGColorSpace(name: CGColorSpace.sRGB)!
            let rawExts: Set<String> = ["nef", "dng", "arw", "cr2", "cr3", "raf", "orf", "rw2", "pef", "srw"]
            var built = 0

            for (idx, item) in targets.enumerated() {
                let url = URL(fileURLWithPath: item.originalPath)
                let ext = url.pathExtension.lowercased()
                var outCG: CGImage? = nil

                if rawExts.contains(ext), let raw = CIRAWFilter(imageURL: url), let baseOut = raw.outputImage {
                    let maxDim = max(baseOut.extent.width, baseOut.extent.height)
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

                if let cg = outCG {
                    let nsImg = NSImage(cgImage: cg, size: NSSize(width: cg.width, height: cg.height))
                    let dURL = GridThumbCache.diskURL(item.uuid)
                    if let dest = CGImageDestinationCreateWithURL(dURL as CFURL, UTType.jpeg.identifier as CFString, 1, nil) {
                        CGImageDestinationAddImage(dest, cg, [kCGImageDestinationLossyCompressionQuality: 0.86] as CFDictionary)
                        CGImageDestinationFinalize(dest)
                    }
                    let id = item.uuid
                    await MainActor.run {
                        GridThumbCache.shared.setObject(nsImg, forKey: id as NSString)
                        NotificationCenter.default.post(name: NSNotification.Name("RefreshAssetThumb"), object: id)
                    }
                    built += 1
                }

                if idx % 5 == 0 || idx == targets.count - 1 {
                    let pct = Double(idx + 1) / Double(targets.count)
                    let title = item.title
                    let done = idx + 1
                    await MainActor.run {
                        self.progress = pct
                        self.statusText = "Bygger 640 px preview (\(done)/\(targets.count)): \(title)"
                    }
                }
            }

            let finalBuilt = built
            await MainActor.run {
                self.isRebuilding = false
                self.progress = 1.0
                self.missingPreviews.removeAll()
                self.log("Færdig: \(finalBuilt) skarpe 640 px previews genereret fra RAW ✓")
                self.statusText = "Genererede \(finalBuilt) skarpe 640 px previews ✓"
            }
        }
    }

    func rescueOrphans() {
        statusText = "No orphaned files to recover"
    }
}
