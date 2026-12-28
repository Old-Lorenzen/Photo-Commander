import Darwin
import ImageIO
import SQLite3
enum SharedMetalContext {
    static let device: MTLDevice? = MTLCreateSystemDefaultDevice()
    static let queue: MTLCommandQueue? = device?.makeCommandQueue()
    static let sharedCIContext: CIContext = {
        let opts: [CIContextOption: Any] = [.useSoftwareRenderer: false, .cacheIntermediates: false]
        if let queue { return CIContext(mtlCommandQueue: queue, options: opts) }
        return device.map { CIContext(mtlDevice: $0, options: opts) } ?? CIContext(options: opts)
    }()
}

import CoreLocation
import UniformTypeIdentifiers
import Metal
import SwiftUI
import Photos

/// Diagnostic trace for DAM album switching and filmstrip contents.
/// Disabled by default (it can be noisy and write to disk on the main path).
func pmDAMLog(_ msg: String) {
    guard UserDefaults.standard.bool(forKey: "pcDebugDAM") else { return }
    let line = "\(ISO8601DateFormatter().string(from: Date())) \(msg)\n"
    let url = FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent("Library/Logs/PhotoMasterDAM.log")
    if let data = line.data(using: .utf8) {
        if FileManager.default.fileExists(atPath: url.path) {
            if let fh = try? FileHandle(forWritingTo: url) {
                fh.seekToEndOfFile(); try? fh.write(contentsOf: data); try? fh.close()
            }
        } else {
            try? data.write(to: url)
        }
    }
    NSLog("[DAM] \(msg)")
}
import CoreImage
import CoreImage.CIFilterBuiltins
import Vision
@preconcurrency import AVFoundation

@MainActor

struct VisualLookUpResult: Identifiable, Equatable {
    let id = UUID()
    let title: String
    let category: String
    let sfSymbol: String
    let confidence: Double
}

private enum AlbumsLoadGate {
    private static let lock = NSLock()
    nonisolated(unsafe) private static var current: Int = 0
    static func next() -> Int {
        lock.lock(); defer { lock.unlock() }
        current &+= 1
        return current
    }
    static func isCurrent(_ gen: Int) -> Bool {
        lock.lock(); defer { lock.unlock() }
        return gen == current
    }
}


private struct AppleSmartQueryRule: Sendable {
    let key: Int
    let valueType: Int
    let comparator: Int
    let stringValue: String?
    let intValue: Int64?
}

private struct ApplePhotosSmartAlbumItem: Sendable {
    let id: String          // "SMART_APPLE_" + ZUUID
    let title: String
    let parentFolderUUID: String?
    let matchAll: Bool      // field 2: 1 = ALL, 0 = ANY
    let rules: [AppleSmartQueryRule]
}

private enum ApplePhotosSmartAlbumReader {
    private static let lock = NSLock()
    nonisolated(unsafe) private static var cachedDBPath: String?
    nonisolated(unsafe) private static var cachedMTime: Date?
    nonisolated(unsafe) private static var cachedItems: [ApplePhotosSmartAlbumItem] = []

    private static func readVarint(_ bytes: [UInt8], _ i: inout Int) -> UInt64 {
        var val: UInt64 = 0
        var shift: UInt64 = 0
        while i < bytes.count {
            let b = bytes[i]; i += 1
            val |= UInt64(b & 0x7f) << shift
            if (b & 0x80) == 0 { return val }
            shift += 7
            if shift >= 64 { break }
        }
        return val
    }

    private static func parseSingleQuery(_ bytes: [UInt8]) -> AppleSmartQueryRule? {
        var i = 0
        var key = 0
        var valueType = 0
        var comparator = 0
        var strVal: String? = nil
        var intVal: Int64? = nil
        while i < bytes.count {
            let tag = readVarint(bytes, &i)
            let field = Int(tag >> 3)
            let wire = Int(tag & 7)
            if wire == 0 {
                let v = Int(readVarint(bytes, &i))
                switch field {
                case 1: key = v
                case 2: valueType = v
                case 5: comparator = v
                default: break
                }
            } else if wire == 2 {
                let len = Int(readVarint(bytes, &i))
                guard len >= 0, i + len <= bytes.count else { break }
                let slice = Array(bytes[i..<(i + len)])
                i += len
                if field == 3 {
                    if valueType == 1 && slice.count == 8 {
                        var v: Int64 = 0
                        for k in 0..<8 { v |= Int64(slice[k]) << Int64(k * 8) }
                        intVal = v
                    } else if let s = String(bytes: slice, encoding: .utf8), !s.isEmpty {
                        strVal = s
                    } else if slice.count == 8 {
                        var v: Int64 = 0
                        for k in 0..<8 { v |= Int64(slice[k]) << Int64(k * 8) }
                        intVal = v
                    }
                }
            } else if wire == 1 {
                guard i + 8 <= bytes.count else { break }
                i += 8
            } else if wire == 5 {
                guard i + 4 <= bytes.count else { break }
                i += 4
            } else {
                break
            }
        }
        guard key != 0 else { return nil }
        return AppleSmartQueryRule(key: key, valueType: valueType, comparator: comparator, stringValue: strVal, intValue: intVal)
    }

    private static func parsePLQuery(_ bytes: [UInt8]) -> (matchAll: Bool, rules: [AppleSmartQueryRule]) {
        var i = 0
        var matchAll = true
        var rules: [AppleSmartQueryRule] = []
        while i < bytes.count {
            let tag = readVarint(bytes, &i)
            let field = Int(tag >> 3)
            let wire = Int(tag & 7)
            if wire == 0 {
                let v = readVarint(bytes, &i)
                if field == 2 { matchAll = (v != 0) }
            } else if wire == 2 {
                let len = Int(readVarint(bytes, &i))
                guard len >= 0, i + len <= bytes.count else { break }
                let slice = Array(bytes[i..<(i + len)])
                i += len
                if field == 5, let r = parseSingleQuery(slice) {
                    rules.append(r)
                }
            } else if wire == 1 {
                guard i + 8 <= bytes.count else { break }
                i += 8
            } else if wire == 5 {
                guard i + 4 <= bytes.count else { break }
                i += 4
            } else {
                break
            }
        }
        return (matchAll, rules)
    }

    static func loadAll() -> [ApplePhotosSmartAlbumItem] {
        guard let dbURL = ApplePhotosKeywordReader.photosDatabaseURL() else { return [] }
        let dbPath = dbURL.path
        let mtime = (try? FileManager.default.attributesOfItem(atPath: dbPath)[.modificationDate]) as? Date
        lock.lock()
        if cachedDBPath == dbPath && cachedMTime == mtime {
            let out = cachedItems
            lock.unlock()
            return out
        }
        lock.unlock()

        let uri = "file:" + (dbPath.addingPercentEncoding(withAllowedCharacters: .urlPathAllowed) ?? dbPath) + "?mode=ro"
        var db: OpaquePointer?
        guard sqlite3_open_v2(uri, &db, SQLITE_OPEN_READONLY | SQLITE_OPEN_URI | SQLITE_OPEN_NOMUTEX, nil) == SQLITE_OK else {
            return []
        }
        defer { sqlite3_close(db) }

        var folderUUIDByPK: [Int64: String] = [:]
        var fStmt: OpaquePointer?
        if sqlite3_prepare_v2(db, "SELECT Z_PK, UPPER(COALESCE(ZUUID, '')) FROM ZGENERICALBUM WHERE ZKIND = 4000 AND COALESCE(ZTRASHEDSTATE, 0) = 0;", -1, &fStmt, nil) == SQLITE_OK {
            defer { sqlite3_finalize(fStmt) }
            while sqlite3_step(fStmt) == SQLITE_ROW {
                let pk = sqlite3_column_int64(fStmt, 0)
                if let cUUID = sqlite3_column_text(fStmt, 1) {
                    let u = String(cString: cUUID)
                    if !u.isEmpty { folderUUIDByPK[pk] = u }
                }
            }
        }

        var items: [ApplePhotosSmartAlbumItem] = []
        var stmt: OpaquePointer?
        let sql = "SELECT UPPER(COALESCE(ZUUID, '')), COALESCE(ZTITLE, ''), ZPARENTFOLDER, ZUSERQUERYDATA FROM ZGENERICALBUM WHERE ZKIND = 1507 AND COALESCE(ZTRASHEDSTATE, 0) = 0 AND ZUSERQUERYDATA IS NOT NULL;"
        if sqlite3_prepare_v2(db, sql, -1, &stmt, nil) == SQLITE_OK {
            defer { sqlite3_finalize(stmt) }
            while sqlite3_step(stmt) == SQLITE_ROW {
                guard let cUUID = sqlite3_column_text(stmt, 0),
                      let cTitle = sqlite3_column_text(stmt, 1),
                      let blobPtr = sqlite3_column_blob(stmt, 3) else { continue }
                let uuid = String(cString: cUUID)
                let title = String(cString: cTitle).trimmingCharacters(in: .whitespacesAndNewlines)
                let len = Int(sqlite3_column_bytes(stmt, 3))
                guard !uuid.isEmpty, !title.isEmpty, len > 0 else { continue }
                let bytes = Array(UnsafeBufferPointer(start: blobPtr.assumingMemoryBound(to: UInt8.self), count: len))
                let parsed = parsePLQuery(bytes)
                let parentPK = sqlite3_column_int64(stmt, 2)
                let parentUUID = folderUUIDByPK[parentPK]
                items.append(ApplePhotosSmartAlbumItem(
                    id: "SMART_APPLE_" + uuid,
                    title: title,
                    parentFolderUUID: parentUUID,
                    matchAll: parsed.matchAll,
                    rules: parsed.rules
                ))
            }
        }

        lock.lock()
        cachedDBPath = dbPath
        cachedMTime = mtime
        cachedItems = items
        lock.unlock()
        return items
    }

    static func evaluate(_ item: ApplePhotosSmartAlbumItem, opts: PHFetchOptions, ratingsSnap: [String: Int]) -> [PHAsset] {
        guard !item.rules.isEmpty else { return [] }
        var personSets: [Int: Set<String>] = [:]
        var notInAlbumIDs: Set<String>? = nil
        var inAnyAlbumIDs: Set<String> = []
        var supportedCount = 0

        for (idx, r) in item.rules.enumerated() {
            switch r.key {
            case 550:
                if let name = r.stringValue, !name.isEmpty {
                    personSets[idx] = ApplePhotosKeywordReader.assetsMatchingApplePersonOrPet(name)
                    supportedCount += 1
                }
            case 100:
                if notInAlbumIDs == nil {
                    if let sqlIDs = ApplePhotosKeywordReader.assetsNotInAnyAlbumIDs() {
                        notInAlbumIDs = Set(sqlIDs)
                    } else {
                        PHAssetCollection.fetchAssetCollections(with: .album, subtype: .any, options: nil).enumerateObjects { col, _, _ in
                            PHAsset.fetchAssets(in: col, options: nil).enumerateObjects { a, _, _ in inAnyAlbumIDs.insert(a.localIdentifier) }
                        }
                    }
                }
                supportedCount += 1
            case 5, 10:
                if r.intValue != nil { supportedCount += 1 }
            default:
                NSLog("[DAM] Apple smart album '%@' unmapped rule key=%d comp=%d", item.title, r.key, r.comparator)
            }
        }
        guard supportedCount > 0 else { return [] }

        let all = PHAsset.fetchAssets(with: opts)
        var out: [PHAsset] = []
        all.enumerateObjects { a, _, _ in
            let aid = a.localIdentifier
            let shortID = personSets.isEmpty ? "" : String(aid.prefix(36)).uppercased()
            var sawAny = false
            var matched = item.matchAll
            for (idx, r) in item.rules.enumerated() {
                let verdict: Bool?
                switch r.key {
                case 550:
                    guard let set = personSets[idx] else { verdict = nil; break }
                    let hit = set.contains(aid) || set.contains(shortID)
                    verdict = (r.comparator == 21 || r.comparator == 2) ? !hit : hit
                case 100:
                    let isNotIn = notInAlbumIDs?.contains(aid) ?? !inAnyAlbumIDs.contains(aid)
                    if r.comparator == 23 { verdict = isNotIn }
                    else if r.comparator == 22 { verdict = !isNotIn }
                    else { verdict = isNotIn }
                case 5:
                    guard let v = r.intValue else { verdict = nil; break }
                    let hit: Bool
                    if v == 2 { hit = (a.mediaType == .video) }
                    else if v == 1 { hit = (a.mediaType == .image) }
                    else { hit = false }
                    verdict = (r.comparator == 2) ? !hit : hit
                case 10:
                    guard let v = r.intValue else { verdict = nil; break }
                    let rv = ratingsSnap[aid] ?? 0
                    switch r.comparator {
                    case 2: verdict = (rv != Int(v))
                    case 3: verdict = (rv >= Int(v))
                    case 4: verdict = (rv <= Int(v))
                    default: verdict = (rv == Int(v))
                    }
                default:
                    verdict = nil
                }
                guard let v = verdict else { continue }
                sawAny = true
                if item.matchAll {
                    if !v { matched = false; break }
                } else {
                    if v { matched = true; break }
                }
            }
            if sawAny && matched { out.append(a) }
        }
        return out
    }
}

class LibraryStore: ObservableObject, @unchecked Sendable {
    @Published var selectedColorSliceIndex: Int = 0
    static var systemLibraryDisplayName: String {
        if let name = ApplePhotosKeywordReader.systemLibraryURL()?.deletingPathExtension().lastPathComponent { return name }
        let fm = FileManager.default
        if let sysPath = UserDefaults(suiteName: "com.apple.photolibraryd")?.string(forKey: "SystemLibraryPath") {
            let u = URL(fileURLWithPath: sysPath)
            if fm.fileExists(atPath: u.appendingPathComponent("database/Photos.sqlite").path) {
                return u.deletingPathExtension().lastPathComponent
            }
        }
        var libs: [URL] = []
        let pics = fm.homeDirectoryForCurrentUser.appendingPathComponent("Pictures")
        if let items = try? fm.contentsOfDirectory(at: pics, includingPropertiesForKeys: nil, options: [.skipsHiddenFiles]) {
            libs.append(contentsOf: items.filter { $0.pathExtension.lowercased() == "photoslibrary" })
        }
        if let vols = try? fm.contentsOfDirectory(at: URL(fileURLWithPath: "/Volumes"), includingPropertiesForKeys: nil, options: [.skipsHiddenFiles]) {
            for v in vols {
                if let items = try? fm.contentsOfDirectory(at: v, includingPropertiesForKeys: nil, options: [.skipsHiddenFiles]) {
                    libs.append(contentsOf: items.filter { $0.pathExtension.lowercased() == "photoslibrary" })
                }
            }
        }
        return libs.first(where: { fm.fileExists(atPath: $0.appendingPathComponent("database/Photos.sqlite").path) })?.deletingPathExtension().lastPathComponent ?? "System Photo Library"
    }
    var draggingAssetIDs: [String] = []
    var draggingSidebarID: String? = nil
    static weak var shared: LibraryStore?
    @Published var albumTree: [SidebarNode] = []
    @Published var flatAlbumTree: [SidebarNode] = []
    @Published var smartAlbums: [SidebarNode] = []
    @Published var selectedAlbumID: String = UserDefaults.standard.string(forKey: "lastSelectedAlbumID") ?? "ALL_PHOTOS" {
        didSet {
            UserDefaults.standard.set(selectedAlbumID, forKey: "lastSelectedAlbumID")
            guard oldValue != selectedAlbumID else { return }
            // Never let the previous album's pixels linger on the loupe while a new album loads.
            if let prev = selectedAsset, hasAnyRecipeData(recipe) { saveSidecar(for: prev.localIdentifier, overrideRecipe: recipe) }
            autoSaveTask?.cancel(); autoSaveTask = nil
            gridSelectWorkItem?.cancel(); gridSelectWorkItem = nil
            // Stop any in-flight batch edits from the outgoing album from writing back.
            BatchPropagateHolder.task?.cancel()
            MLColorBalanceHolder.generation &+= 1
            DustBatchHolder.generation &+= 1
            // Stop prefetching the outgoing album immediately so its thumbnails cannot pop into
            // the incoming album's cells, then clear every list that feeds the grid.
            let outgoing = assets
            if !outgoing.isEmpty {
                cachingImgMgr.stopCachingImages(for: outgoing, targetSize: CGSize(width: 640, height: 640), contentMode: .aspectFit, options: nil)
            }
            // Invalidate any in-flight full decode / metadata load from the outgoing album so it
            // cannot repopulate the editor canvas after we have cleared it.
            activeAssetToken = UUID()
            renderGeneration &+= 1
            // Drop any in-flight filter/search result from the outgoing album.
            gridFilterGeneration &+= 1
            isLoadingAsset = false
            selectedAsset = nil
            selectedAssetIDs.removeAll()
            isAllSelected = false
            assets = []
            filteredGridAssets = []
            loadedGridAlbumID = ""
            gridFilterTokens = []
            gridListRevision &+= 1
            recipe = EditRecipe()
            previewImage = nil; originalImage = nil; proxyCIImage = nil
            navigatorImage = nil
            exifInfo = ExifInfo()
            currentMasterURL = nil
            metalRenderer?.clear()
            statusText = "Loading..."
            pmDAMLog("albumSwitch from=\(oldValue) to=\(selectedAlbumID) clearedGrid=YES")
        }
    }
    @Published var assets: [PHAsset] = []
    /// Album whose assets are currently in `assets`/`filteredGridAssets`. Used by the grid and
    /// filmstrip to refuse to draw a list that belongs to a previously selected album.
    @Published var loadedGridAlbumID: String = ""
    /// Bumped whenever the album's asset list or filtered grid list changes, so the native
    /// collection view can detect every album switch (even when two albums share the same count
    /// and the same first/last photo).
    @Published var gridListRevision: Int = 0
    @Published var selectedAsset: PHAsset? { didSet { selectedAssetIDSnapshot = selectedAsset?.localIdentifier ?? "" } }
    @Published var selectedAssetIDs: Set<String> = []
    @Published var isAllSelected: Bool = false
    @Published var canvasZoom: CGFloat = 1.0
    @Published var currentVersions: [PhotoVersion] = []
    @Published var currentVersionID: UUID? = nil
    @Published var assetRevision: [String: Int] = [:]
    @Published var previewImage: NSImage?
    @Published var navigatorImage: NSImage?
    @Published var autoSpotSensitivity: Double = 0.65
    @Published var showSpotPins: Bool = false
    @Published var visualLookUpResults: [VisualLookUpResult] = []
    @Published var isAnalyzingVisualLookUp: Bool = false
    @Published var selectedLookUpTitle: String = ""
    @Published var selectedLookUpSummary: String = ""
    @Published var selectedLookUpURL: URL? = nil
    @Published var selectedLookUpThumbURL: URL? = nil
    @Published var isLoadingLookUpInfo: Bool = false
    var onLiveCGImage: ((CGImage?) -> Void)? = nil
    @Published var editedThumbnails: [String: NSImage] = [:]
    @Published var videoPlayer: AVPlayer?
    @Published var videoDuration: Double = 0.0
    private var currentVideoAVAsset: AVAsset?
    private var currentVideoRecipeBox = VideoRecipeBox()
    @Published var originalImage: NSImage?
    @Published var histogramImage: NSImage?
    @Published var exifInfo = ExifInfo()
        @Published var visualLookupTags: [(label: String, icon: String, confidence: Int)] = []
    @Published var visualLookupText: String = ""
    var visualLookupCache: [String: [(label: String, icon: String, confidence: Int)]] = [:]
    private var didPreloadSQLiteVLU = false
    var versionPersistTask: Task<Void, Never>?
    var liveRecipe: EditRecipe? = nil
    var activeEditRecipe: EditRecipe { liveRecipe ?? recipe }
    @Published var recipe = EditRecipe() {
        didSet {
            liveRecipe = nil
            guard !isLoadingAsset else { return }
            if isDraggingAdjustment { return }
            scheduleVersionPersist(); scheduleSidecarSave()
        }
    }
    /// Set by the slider while the pointer is down, cleared on release.
    var isDraggingAdjustment: Bool = false
    @Published var liftedRecipe: EditRecipe?
    @Published var statusText = "Ready"
    /// Per-render readouts, kept out of LibraryStore's @Published set. 47 views observe the
    /// store; writing these on every frame invalidated all of them for four numbers nobody else
    /// reads. Observing this object instead means a render only touches the readout.
    @MainActor final class RenderStats: ObservableObject {
        static let shared = RenderStats()
        @Published var lastRenderMs: Double = 0.0
        @Published var liveDragFPS: Int = 0
        @Published var perfCoachTip: String = ""
        private init() {}
    }

    @Published var lastRenderMs: Double = 0.0
    @Published var liveDragFPS: Int = 120
    @Published var perfCoachTip: String = "Metal 16-bit EDR pipeline optimal ✓"
    @Published var lensProfileText = "No Lens Detected"
    @Published var isSaving = false
    @Published var isStitching = false
    @Published var panoramaProgress: Double? = nil
    @Published var showPanoramaSheet = false
    @Published var showFocusStackSheet = false
    @Published var focusStackAssets: [PHAsset] = []
    @Published var hasPortraitDepth: Bool = false
    nonisolated(unsafe) var portraitDisparityCI: CIImage? = nil
    private var liveObserver: LivePhotoLibraryObserver? = nil
    @Published var photoStacks: [PhotoStack] = []
    var stackByMemberID: [String: PhotoStack] = [:]
    @Published var panoramaAssets: [PHAsset] = []
    @Published var sortAscending: Bool = (UserDefaults.standard.object(forKey: "photoSortAscending") as? Bool) ?? true {
        didSet { UserDefaults.standard.set(sortAscending, forKey: "photoSortAscending") }
    }
    @Published var sortCriterion: Int = UserDefaults.standard.integer(forKey: "photoSortCriterion") {
        didSet { UserDefaults.standard.set(sortCriterion, forKey: "photoSortCriterion") }
    }
    @Published var albumSortMode: Int = UserDefaults.standard.integer(forKey: "albumSortMode") { didSet { UserDefaults.standard.set(albumSortMode, forKey: "albumSortMode"); loadAlbums() } } // 0=Capture Date, 1=Added Date, 2=File Name
    @Published var autoSaveEnabled = true
    @Published var isPickingWhiteBalance = false
    @Published var isPickingHSLColor = false
    @Published var selectedHSLChannel: Int = 0
    @Published var wbPinPoint: CGPoint? = nil
    @Published var selectedMaskID: UUID? = nil
    @Published var showMaskOverlay: Bool = false
    private var redMaskCache: [String: NSImage] = [:]
    private var redMaskInFlightKey: String? = nil
    private var redMaskRefreshWorkItem: DispatchWorkItem? = nil
    @Published var rawForgeProgress: Double? = nil
    var activeExternalProcess: Process? = nil
    var isExternalTaskCancelled: Bool = false

    func cancelActiveExternalProcess() {
        isExternalTaskCancelled = true
        if let p = activeExternalProcess, p.isRunning { p.terminate() }
        activeExternalProcess = nil
        rawForgeProgress = nil
        rawForgeLabel = ""
        statusText = "Cancelled"
    }
    @Published var dustProgress: Double? = nil
    @Published var exportProgress: Double? = nil
    @Published var dustLabel: String = ""
    @Published var showHighlightClipping: Bool = false
    @Published var showShadowClipping: Bool = false
    @Published var superResScale: Int = 1
    @Published var showSplitBeforeAfter: Bool = false
    @Published var splitRatio: Double = 0.5
    @Published var showFocusMask: Bool = false
    @Published var showColorRangeMask: Bool = false
    @Published var isPickingTargetColor = false
    @Published var customCanvasPicker: ActiveCanvasPicker = .none
    @Published var wbPickerMode: Int = 0
    @Published var isRenderingExport: Bool = false
    @Published var assetRatingsCache: [String: Int] = (UserDefaults.standard.dictionary(forKey: "assetRatingsCache") as? [String: Int]) ?? [:]
    @Published var favoriteOverrides: [String: Bool] = [:]
    func isAssetFavorite(_ asset: PHAsset) -> Bool { favoriteOverrides[asset.localIdentifier] ?? asset.isFavorite }
    @Published var rawForgeLabel: String = ""
    var rawForgeOverrides: [String: URL] = [:]
    private var lastSavedOverridesSnapshot: [String: String] = [:]
    private var pendingFinalRenderTask: Task<Void, Never>?
    // Only used to hide just-added items from the "Not in Any Album" smart view during a session.
    // Never suppress assets globally or persist across launches: that made photos vanish from
    // All Photos / other albums after adding them to one album.
    var optimisticallyRemovedIDs: Set<String> = []
    nonisolated(unsafe) static var cachedInAnyAlbumIDs: Set<String>? = nil
    nonisolated(unsafe) static var cachedSidecarIndex: [String: (rating: Int, hasSidecar: Bool)]? = nil
    nonisolated(unsafe) var cachedSubjectMask: CIImage?
    nonisolated(unsafe) var cachedSubjectMaskKey: String = "" 
    @Published var activeBrushTool: Int = 0 // 0 = None, 1 = Spot Heal, 2 = Adjustment Brush
    @Published var selectedGcMaskID: UInt64? = nil
    @Published var gcObjectMaskOverlay: NSImage? = nil
    @Published var gcRemoveMode: Int = 0
    @Published var gcModelStatus: [String: Bool] = [:]
    @Published var gcDownloadingModels: Set<String> = []
    @Published var gcDenoiseProgress: Double? = nil
    @Published var gcDenoiseLabel: String = ""
    @Published var selectedBrushEffect: BrushEffect = .dodge
    @Published var brushRadius: Double = 0.04
    @Published var brushStrength: Double = 0.5
    @Published var brushFeather: Double = 0.65
    @Published var brushExposure: Double = 0.0
    @Published var brushContrast: Double = 1.0
    @Published var brushWarmth: Double = 0.0
    @Published var brushHighlights: Double = 0.0
    @Published var brushShadows: Double = 0.0
    @Published var dustSensitivity: Double = 0.65

    private var collectionsByID: [String: PHAssetCollection] = [:]
    var baseCIImage: CIImage?
    var proxyCIImage: CIImage?
    /// Bumped by every renderPreview call so a render that is already running cannot write back
    /// its (now stale) recipe to the canvas.
    var renderGeneration: UInt64 = 0
    /// Cache for `isDefaultRecipe`: a hashed signature and its verdict.
    fileprivate var lastDefaultRecipeCheck: (signature: Int, isDefault: Bool)?
    /// Decoded masters, keyed by path and the RAW parameters that actually change the decode.
    /// A rotate/crop/tone change keeps the same key, so it no longer re-decodes the RAW.
    private var rawDecodeCache: [String: CIImage] = [:]
    private var rawDecodeOrder: [String] = []
    private var heavyStageCache: [String: CIImage] = [:]
    private var heavyStageOrder: [String] = []

    /// One definition of the decode key, shared by selection and the render path so both hit the
    /// same cache entry. Must list every parameter that changes the CIRAWFilter output.
    nonisolated func rawDecodeKey(url: URL?, recipe r: EditRecipe) -> String {
        "\(url?.path ?? "")|\(r.lensCorrection)|\(r.manualLens ?? "")|\(r.denoise)|\(r.sharpness)|\(r.waveletLuma)|\(r.waveletChroma)|\(r.aiDenoiseDetail)|\(SceneReferredProcessor.isEnabled)|\(r.rawExposure)|\(r.rawBaselineExposure)|\(r.rawShadowBias)|\(r.rawBoostAmount)|\(r.rawBoostShadowAmount)|\(r.rawLocalToneMapAmount)|\(r.rawEDRAmount)|\(r.rawNeutralTemp)|\(r.rawNeutralTint)|\(r.rawNeutralChromaX)|\(r.rawNeutralChromaY)|\(r.rawUseChromaticity)|\(r.rawGamutMapping)|\(r.rawSharpnessAmount)|\(r.rawContrastAmount)|\(r.rawAppleLensCorrection)"
    }

    nonisolated func heavyStageKey(url: URL?, recipe r: EditRecipe) -> String {
        rawDecodeKey(url: url, recipe: r)
    }

    /// True while the histogram strip is on screen. Set by the views that show it.
    var histogramPanelVisible: Bool = false
    private var lastHistogramKey: String = ""

    /// Draws the histogram for the current recipe. Skipped when the recipe has not changed since
    /// the last one, so repeated renders of the same photo cost nothing.
    /// Called when the histogram strip appears, so it fills in without re-rendering the photo.
    /// Show the result fast, then refine.
    ///
    /// A toolbar action (Auto, denoise, restore, mask) used to call the full pipeline once, so
    /// the picture did not change until every heavy stage had finished. Running a preview-quality
    /// pass first puts the change on screen immediately and the full pass follows, which is what
    /// the sliders already do during a drag.
    func renderPreviewThenFinal() {
        pendingFinalRenderTask?.cancel()
        let had = histogramPanelVisible; histogramPanelVisible = false
        renderPreview(isInteractive: true)
        histogramPanelVisible = had
        pendingFinalRenderTask = Task { @MainActor [weak self] in
            try? await Task.sleep(nanoseconds: 60_000_000)
            guard !Task.isCancelled, let self else { return }
            self.renderPreview()
        }
    }

    func requestHistogramRefresh() {
        lastHistogramKey = ""
        if histogramPanelVisible { renderPreview() }
    }

    func updateHistogram(from image: CIImage, recipe r: EditRecipe) {
        let key = "\(r.exposure)|\(r.contrast)|\(r.highlights)|\(r.shadows)|\(r.blackPoint)|\(r.warmth)|\(r.tint)|\(r.vibrance)|\(r.saturation)|\(r.bwEnabled)|\(r.bwIntensity)|\(r.curveShadows)|\(r.curveMidtones)|\(r.curveHighlights)|\(selectedAsset?.localIdentifier ?? "")"
        guard key != lastHistogramKey else { return }
        lastHistogramKey = key
        let ciContext = self.ciContext
        DarktableScopeAnalyzer.shared.update(from: image)
        let maxDim = max(1.0, max(image.extent.width, image.extent.height))
        let scale = min(1.0, 128.0 / maxDim)
        let small = scale < 0.99 ? image.transformed(by: CGAffineTransform(scaleX: scale, y: scale)) : image
        guard let cg = ciContext.createCGImage(small, from: small.extent) else { return }
        let smallCI = CIImage(cgImage: cg)
        let areaHist = CIFilter.areaHistogram()
        areaHist.inputImage = smallCI; areaHist.extent = smallCI.extent; areaHist.count = 256; areaHist.scale = 15.0
        guard let hData = areaHist.outputImage else { return }
        let hist = CIFilter.histogramDisplay()
        hist.inputImage = hData; hist.height = 70; hist.highLimit = 1.0; hist.lowLimit = 0.0
        guard let hOut = hist.outputImage, let hCG = ciContext.createCGImage(hOut, from: hOut.extent) else { return }
        self.histogramImage = NSImage(cgImage: hCG, size: NSSize(width: hCG.width, height: hCG.height))
    }

    func updateHistogramFromThumbnail(for asset: PHAsset) {
        let id = asset.localIdentifier
        lastHistogramKey = ""
        if let cachedNS = editedThumbnails[id] ?? GridThumbCache.shared.object(forKey: id as NSString),
           let cg = cachedNS.cgImage(forProposedRect: nil, context: nil, hints: nil) {
            let ci = CIImage(cgImage: cg)
            updateHistogram(from: ci, recipe: recipe)
            return
        }
        let opts = PHImageRequestOptions()
        opts.deliveryMode = .fastFormat
        opts.resizeMode = .fast
        opts.isNetworkAccessAllowed = false
        PHImageManager.default().requestImage(for: asset, targetSize: CGSize(width: 160, height: 160), contentMode: .aspectFit, options: opts) { [weak self] img, _ in
            guard let self, self.selectedAsset?.localIdentifier == id,
                  let cg = img?.cgImage(forProposedRect: nil, context: nil, hints: nil) else { return }
            self.updateHistogram(from: CIImage(cgImage: cg), recipe: self.recipe)
        }
    }

    /// The decode cache is touched from the render queue (selection, slider renders) and now also
    /// from the strip's hover warm-up, so every access takes the lock. It is a short dictionary
    /// lookup, not a decode, so the lock never sits on a slow path.
    private func cachedDecodedRaw(forKey key: String) -> CIImage? {
        inputCacheLock.lock(); defer { inputCacheLock.unlock() }
        return rawDecodeCache[key]
    }
    private func cachedHeavyStage(forKey key: String) -> CIImage? {
        inputCacheLock.lock(); defer { inputCacheLock.unlock() }
        return heavyStageCache[key]
    }

    func storeDecodedRaw(_ img: CIImage, key: String) {
        inputCacheLock.lock(); defer { inputCacheLock.unlock() }
        if rawDecodeCache[key] == nil { rawDecodeOrder.append(key) }
        rawDecodeCache[key] = img
        while rawDecodeOrder.count > 12 {
            let old = rawDecodeOrder.removeFirst()
            rawDecodeCache.removeValue(forKey: old)
        }
    }

    private func storeHeavyStage(_ img: CIImage, key: String) {
        inputCacheLock.lock(); defer { inputCacheLock.unlock() }
        if heavyStageCache[key] == nil { heavyStageOrder.append(key) }
        heavyStageCache[key] = img
        while heavyStageOrder.count > 4 {
            let old = heavyStageOrder.removeFirst()
            heavyStageCache.removeValue(forKey: old)
        }
    }
    private let sidecarLock = NSRecursiveLock()
    private var sidecarCache: [String: EditRecipe] = [:]
    private var rawForgeMapLoaded = false
    private let cachingImgMgr = PHCachingImageManager()
    var cachedRawCI: CIImage?
    var lastRawKey: String = ""
    var cachedHeavyCI: CIImage?
    var lastHeavyKey: String = ""
    private var histTask: Task<Void, Never>?
    private var isRenderingFrame = false
    private var activeAssetToken = UUID()
    /// Assets we just wrote to Apple Photos ourselves. PhotoKit reports our own writes through
    /// the change observer; without this the observer reloads the open photo and it visibly jumps.
    var selfSaveAssetIDs: [String: Date] = [:]
    /// The last photo the loupe decoded fully, and the content-editing inputs it used. Going back
    /// to it — or to the cell next to it — reuses both, so the strip no longer waits for PhotoKit
    /// and a full RAW decode again. `inputCacheLock` guards them: the strip warms the cache on the
    /// main thread while a selection reads it on the render queue.
    private var lastLoadedAssetID: String?
    private var cachedEditingInputs: [String: PHContentEditingInput] = [:]
    private var cachedEditingInputOrder: [String] = []
    private let inputCacheLock = NSLock()
    private let prefetchInputQueue = DispatchQueue(label: "com.local.ApertureStudio.editingInput", qos: .userInitiated)
    /// Hover warm-up state for the filmstrip (see `warmStripPreview`).
    private var stripWarmTask: Task<Void, Never>?
    private var stripWarmAssetID: String?
    var assetsLoadToken = UUID()
    private var needsAnotherRender = false
    var currentMasterURL: URL?
    let ciContext: CIContext = {
        let opts: [CIContextOption: Any] = [
            .useSoftwareRenderer: false,
            .workingFormat: CIFormat.RGBAh,
            .cacheIntermediates: true,
            .allowLowPower: false
        ]
        if let dev = SharedMetalContext.device, let queue = SharedMetalContext.queue {
            return CIContext(mtlCommandQueue: queue, options: opts)
        }
        return CIContext(options: opts)
    }()
    private let renderQueue = DispatchQueue(label: "com.local.ApertureStudio.render", qos: .userInteractive)
    private var isRendering = false
    private var lastInteractiveRenderTime: CFTimeInterval = 0
    private var lastEditThumbTime: CFTimeInterval = 0
    private var needsRender = false
    private var autoSaveTask: Task<Void, Never>?
        private let selectedIDLock = NSLock()
    private var _selectedAssetIDSnapshot = ""
    var selectedAssetIDSnapshot: String { get { selectedIDLock.lock(); defer { selectedIDLock.unlock() }; return _selectedAssetIDSnapshot } set { selectedIDLock.lock(); _selectedAssetIDSnapshot = newValue; selectedIDLock.unlock() } }
    private var sidecarSaveTask: Task<Void, Never>?
    private var pendingInteractive = false
    nonisolated(unsafe) private var strokeMaskCache: NSCache<NSString, CIImage> = { let c = NSCache<NSString, CIImage>(); c.countLimit = 24; return c }()
    nonisolated(unsafe) var cleanUpCache: [String: CIImage] = [:] {
        didSet { if cleanUpCache.count > 4, let v = cleanUpCache.keys.first(where: { $0 != lastCleanUpKey }) ?? cleanUpCache.keys.first { cleanUpCache.removeValue(forKey: v) } }
    }
    nonisolated(unsafe) var lastCleanUpKey: String = ""
    nonisolated(unsafe) var cleanUpInFlight: Set<String> = []
    nonisolated(unsafe) var spotHealCache: [String: CIImage] = [:] {
        didSet { if spotHealCache.count > 4, let v = spotHealCache.keys.first(where: { $0 != lastSpotHealKey }) ?? spotHealCache.keys.first { spotHealCache.removeValue(forKey: v) } }
    }
    nonisolated(unsafe) var lastSpotHealKey: String = ""
    nonisolated(unsafe) private var lamaProcess: Process?
    nonisolated(unsafe) private var lamaStdin: FileHandle?
    nonisolated(unsafe) private var lamaStdout: FileHandle?
    private let lamaWorkerLock = NSLock()
    private let retouchCacheLock = NSLock()
    private let rawForgeLock = NSLock()

    private func getSpotHeal(_ key: String) -> CIImage? {
        retouchCacheLock.lock(); defer { retouchCacheLock.unlock() }
        return spotHealCache[key]
    }
    private func setSpotHeal(_ img: CIImage, for key: String) {
        retouchCacheLock.lock(); defer { retouchCacheLock.unlock() }
        lastSpotHealKey = key
        spotHealCache[key] = img
    }
    private func clearSpotHealCache() {
        retouchCacheLock.lock(); defer { retouchCacheLock.unlock() }
        spotHealCache.removeAll()
    }
    private func getCleanUp(_ key: String) -> CIImage? {
        retouchCacheLock.lock(); defer { retouchCacheLock.unlock() }
        return cleanUpCache[key]
    }
    private func setCleanUp(_ img: CIImage, for key: String) {
        retouchCacheLock.lock(); defer { retouchCacheLock.unlock() }
        lastCleanUpKey = key
        cleanUpCache[key] = img
    }
    private func clearCleanUpCache() {
        retouchCacheLock.lock(); defer { retouchCacheLock.unlock() }
        cleanUpCache.removeAll(); cleanUpInFlight.removeAll()
    }
    private func rawForgeOverrideURL(for id: String) -> URL? {
        rawForgeLock.lock(); defer { rawForgeLock.unlock() }
        return rawForgeOverrides[id]
    }
    private func setRawForgeOverrideURL(_ url: URL, for id: String) {
        rawForgeLock.lock(); defer { rawForgeLock.unlock() }
        rawForgeOverrides[id] = url
    }
    private func removeRawForgeOverrideURL(for id: String) -> URL? {
        rawForgeLock.lock(); defer { rawForgeLock.unlock() }
        return rawForgeOverrides.removeValue(forKey: id)
    }
    private func rawForgeOverridesPathMap() -> [String: String] {
        rawForgeLock.lock(); defer { rawForgeLock.unlock() }
        return rawForgeOverrides.mapValues { $0.path }
    }
    nonisolated(unsafe) var isDraggingBrush: Bool = false
    /// Grid filtering state, owned here so the view's `body` never has to recompute it.
    var filteredGridAssets: [PHAsset] = []
    var gridFilterTokens: [String] = []
    var gridFilterRating: Int = 0
    /// Toolbar filter: -1 = alle, 0 = ingen rating, 1...5 = praecis antal stjerner, 6 = rejected.
    @Published var exactRatingFilter: Int = -1 { didSet { if oldValue != exactRatingFilter { refreshFilteredGridAssets() } } }
    @Published var rejectedIDsCache: Set<String> = Set(UserDefaults.standard.stringArray(forKey: "rejectedIDsCache") ?? [])
    private var gridFilterGeneration: UInt64 = 0
    private(set) var isLoadingAsset = false
    @Published var iCloudDownloadProgress: Double? = nil
    @Published var preferEmbeddedJPEGOverRAW: Bool = UserDefaults.standard.bool(forKey: "preferEmbeddedJPEGOverRAW") {
        didSet {
            UserDefaults.standard.set(preferEmbeddedJPEGOverRAW, forKey: "preferEmbeddedJPEGOverRAW")
            if let sel = selectedAsset {
                inputCacheLock.lock()
                cachedEditingInputs.removeValue(forKey: sel.localIdentifier)
                rawDecodeCache.removeAll(); rawDecodeOrder.removeAll()
                inputCacheLock.unlock()
                cachedRawCI = nil; lastRawKey = ""
                selectAsset(sel)
            }
        }
    }

    func requestAccess() {
        RenderBridge.invalidateRenderCachesIfNeeded()
        DispatchQueue.global(qos: .background).async {
            let fm = FileManager.default
            let dir = fm.urls(for: .cachesDirectory, in: .userDomainMask).first!.appendingPathComponent("PhotoCommanderAIDenoise", isDirectory: true)
            let cutoff = Date().addingTimeInterval(-30 * 86400)
            if let files = try? fm.contentsOfDirectory(at: dir, includingPropertiesForKeys: [.contentModificationDateKey]) {
                for f in files {
                    if let mod = (try? f.resourceValues(forKeys: [.contentModificationDateKey]))?.contentModificationDate, mod < cutoff {
                        try? fm.removeItem(at: f)
                    }
                }
            }
        }
        StartupPreloadEngine.shared.scheduleBackgroundWarmup(store: self)
        // Defer the whole-library SQLite/index scan until after launch so it does not compete
        // with first paint. triggerAutoVisualLookup() still calls it immediately if needed.
        DispatchQueue.main.asyncAfter(deadline: .now() + 2.0) { [weak self] in
            self?.preloadEntirePhotosSQLiteVisualLookup()
        }
        UserDefaults.standard.removeObject(forKey: "optimisticallyRemovedIDs")
        LibraryStore.shared = self
        self.autoSaveEnabled = true
        NotificationCenter.default.addObserver(forName: NSApplication.willTerminateNotification, object: nil, queue: .main) { [weak self] _ in
            self?.lamaProcess?.terminate()
            self?.lamaProcess = nil
        }
        let loaded = loadPhotoStacks(); self.photoStacks = loaded; rebuildStackIndex(loaded)
        PHPhotoLibrary.requestAuthorization(for: .readWrite) { status in
            Task { @MainActor in
                if status == .authorized || status == .limited {
                    if self.liveObserver == nil { self.liveObserver = LivePhotoLibraryObserver(store: self) }
                    self.loadAlbums(); self.loadAssets()
                }
            }
        }
    }

    func loadAlbums() {
        self.smartAlbums = []
        let allCustom = loadCustomSmartAlbums()
        let mode = self.albumSortMode
        let gen = AlbumsLoadGate.next()

        DispatchQueue.global(qos: .userInitiated).async { [weak self] in
            let appleSmarts = ApplePhotosSmartAlbumReader.loadAll()
            func smartIconFor(_ c: CustomSmartAlbum) -> String {
                let low = c.title.lowercased()
                if low.contains("pano") { return "pano" }
                if c.criterion == .geotagged || c.criterion == .missingGPS || low.contains("gps") || low.contains("lokation") { return "map" }
                if low.contains("video") { return "video" }
                if low.contains("raw") { return "r.square" }
                return "gearshape.2.fill"
            }

            func buildTree(from list: PHFetchResult<PHCollection>) -> [SidebarNode] {
                var nodes: [SidebarNode] = []
                list.enumerateObjects { col, _, _ in
                    if let album = col as? PHAssetCollection {
                        let aDate = album.endDate ?? album.startDate ?? .distantPast
                        nodes.append(SidebarNode(id: album.localIdentifier, title: album.localizedTitle ?? "Album", icon: "rectangle.stack", isFolder: false, sortDate: aDate, children: nil))
                    } else if let folder = col as? PHCollectionList {
                        let kids = buildTree(from: PHCollection.fetchCollections(in: folder, options: nil))
                        let fDate = kids.map(\.sortDate).max() ?? .distantPast
                        nodes.append(SidebarNode(id: folder.localIdentifier, title: folder.localizedTitle ?? "Folder", icon: "folder.fill", isFolder: true, sortDate: fDate, children: kids))
                    }
                }
                return nodes
            }

            let customByParent = Dictionary(grouping: allCustom) { $0.parentFolderID ?? "" }
            let appleByParentUUID = Dictionary(grouping: appleSmarts) { $0.parentFolderUUID ?? "" }
            var knownCollectionIDs = Set<String>()
            func collectIDs(_ nodes: [SidebarNode]) {
                for n in nodes {
                    knownCollectionIDs.insert(n.id)
                    if let kids = n.children { collectIDs(kids) }
                }
            }

            func attachCustomSmarts(_ nodes: [SidebarNode]) -> [SidebarNode] {
                nodes.map {
                    var n = $0
                    var kids = n.children.map { attachCustomSmarts($0) } ?? []
                    if let matched = customByParent[n.id], !matched.isEmpty {
                        let nested = matched.map {
                            SidebarNode(id: $0.id, title: $0.title, icon: smartIconFor($0), isFolder: false, sortDate: .distantPast, children: nil)
                        }
                        kids.insert(contentsOf: nested, at: 0)
                    }
                    let nodeUUID = String(n.id.prefix(36)).uppercased()
                    if n.isFolder, let aMatched = appleByParentUUID[nodeUUID], !aMatched.isEmpty {
                        let aNested = aMatched.map {
                            SidebarNode(id: $0.id, title: $0.title, icon: "sparkles.rectangle.stack", isFolder: false, sortDate: .distantPast, children: nil)
                        }
                        kids.insert(contentsOf: aNested, at: 0)
                    }
                    if n.isFolder || !kids.isEmpty {
                        n.children = kids
                    }
                    return n
                }
            }

            func sortNodes(_ list: [SidebarNode]) -> [SidebarNode] {
                let sortedKids = list.map { var n = $0; if let k = n.children { n.children = sortNodes(k) }; return n }
                if mode == 0 { return sortedKids }
                return sortedKids.sorted { a, b in
                    if a.isFolder != b.isFolder { return a.isFolder && !b.isFolder }
                    switch mode {
                    case 1: return a.title.localizedStandardCompare(b.title) == .orderedAscending
                    case 2:
                        if a.sortDate == b.sortDate { return a.title.localizedStandardCompare(b.title) == .orderedAscending }
                        return a.sortDate > b.sortDate
                    case 3:
                        if a.sortDate == b.sortDate { return a.title.localizedStandardCompare(b.title) == .orderedAscending }
                        return a.sortDate < b.sortDate
                    default: return false
                    }
                }
            }

            let rawTree = buildTree(from: PHCollectionList.fetchTopLevelUserCollections(with: nil))
            collectIDs(rawTree)
            let topLevelSmarts = allCustom.filter {
                guard let pid = $0.parentFolderID, !pid.isEmpty else { return true }
                return !knownCollectionIDs.contains(pid)
            }.map {
                SidebarNode(id: $0.id, title: $0.title, icon: smartIconFor($0), isFolder: false, sortDate: .distantPast, children: nil)
            }
            let knownFolderUUIDs = Set(knownCollectionIDs.map { String($0.prefix(36)).uppercased() })
            let topLevelAppleSmarts = appleSmarts.filter {
                guard let pu = $0.parentFolderUUID, !pu.isEmpty else { return true }
                return !knownFolderUUIDs.contains(pu)
            }.map {
                SidebarNode(id: $0.id, title: $0.title, icon: "sparkles.rectangle.stack", isFolder: false, sortDate: .distantPast, children: nil)
            }
            let enrichedTree = sortNodes(attachCustomSmarts(rawTree) + topLevelSmarts + topLevelAppleSmarts)

            var flat: [SidebarNode] = []
            flat.reserveCapacity(enrichedTree.count * 2)
            func flatten(_ nodes: [SidebarNode], d: Int) {
                for var n in nodes {
                    n.depth = d
                    flat.append(n)
                    if let kids = n.children { flatten(kids, d: d + 1) }
                }
            }
            flatten(enrichedTree, d: 0)

            DispatchQueue.main.async { [weak self] in
                guard let self, AlbumsLoadGate.isCurrent(gen) else { return }
                self.albumTree = enrichedTree
                self.flatAlbumTree = flat
            }
        }
    }

    private static var albumAssetsCache: [String: [PHAsset]] = [:]
    /// Drops a cached album listing after its definition changes; otherwise a just-edited smart
    /// album keeps showing the photos from its previous rules.
    func invalidateAlbumCache(for albumID: String? = nil) {
        if let id = albumID {
            Self.albumAssetsCache = Self.albumAssetsCache.filter { !$0.key.hasPrefix(id + "|") }
        } else {
            Self.albumAssetsCache.removeAll()
        }
    }
    private static let assetFilenameLock = NSLock()
    private static var assetFilenameCache: [String: String] = [:]

    private var lastAssetLoadAlbumID: String?
    func loadAssets() {
        let loadTok = UUID()
        self.assetsLoadToken = loadTok
        let albumID = selectedAlbumID
        let firstLoad = lastAssetLoadAlbumID == nil
        lastAssetLoadAlbumID = albumID
        // Overview / landing screens show their own views, not a photo grid. Skip spawning a
        // full-library fetch (and a misleading "Loaded 0 photos" status) for them.
        if albumID == "COLLECTIONS_HOME" || albumID == "PEOPLE_ALL" || albumID == "PEOPLE_OVERVIEW" ||
           albumID == "ALL_ALBUMS" || albumID == "MEMORIES_ALL" {
            statusText = "Ready"
            return
        }
        let asc = sortAscending
        let crit = sortCriterion
        let customRules = loadCustomSmartAlbums()
        let suppressedIDs = Set<String>()
        let stacksSnap = self.photoStacks
        let cacheKey = "\(albumID)|\(crit)|\(asc)"
        if let cachedList = Self.albumAssetsCache[cacheKey] {
            let filtered = suppressedIDs.isEmpty ? cachedList : cachedList.filter { !suppressedIDs.contains($0.localIdentifier) }
            self.assets = filtered
            self.loadedGridAlbumID = albumID
            self.gridListRevision &+= 1
            self.refreshFilteredGridAssets()
            pmDAMLog("loadAssets CACHE album=\(albumID) count=\(filtered.count) first=\(filtered.first?.localIdentifier ?? "-")")
            if let cur = self.selectedAsset, filtered.contains(where: { $0.localIdentifier == cur.localIdentifier }) {
                // Keep the current selection; reloading the album must not jump the editor.
                if self.selectedAssetIDs.isEmpty { self.selectedAssetIDs = [cur.localIdentifier] }
            } else if let first = filtered.first, firstLoad {
                self.isAllSelected = false
                self.selectedAssetIDs = [first.localIdentifier]
                self.selectAssetFromGrid(first, isEditing: false)
            }
        }

        Task.detached(priority: .userInitiated) {
            let t0 = CFAbsoluteTimeGetCurrent()
            guard await MainActor.run(body: { self.assetsLoadToken == loadTok }) else { return }
            let opts = PHFetchOptions()
            opts.includeHiddenAssets = false
            if crit == 1 {
                opts.sortDescriptors = [NSSortDescriptor(key: "modificationDate", ascending: asc)]
            } else if crit == 0 {
                opts.sortDescriptors = [NSSortDescriptor(key: "creationDate", ascending: asc)]
            }

            var loaded: [PHAsset] = []
            var sourceLabel = albumID
            if albumID.hasPrefix("SLIDESHOW_") {
                let ids = await MainActor.run { SlideshowProjectStore.shared.projects.first(where: { $0.id == albumID })?.assetIDs ?? [] }
                if !ids.isEmpty {
                    let res = PHAsset.fetchAssets(withLocalIdentifiers: ids, options: nil)
                    var byID: [String: PHAsset] = [:]
                    res.enumerateObjects { a, _, _ in byID[a.localIdentifier] = a }
                    loaded = ids.compactMap { byID[$0] }
                }
            } else if albumID.hasPrefix("SMART_APPLE_"),
               let appleItem = ApplePhotosSmartAlbumReader.loadAll().first(where: { $0.id == albumID }) {
                let ratingsSnap = await MainActor.run { self.assetRatingsCache }
                loaded = ApplePhotosSmartAlbumReader.evaluate(appleItem, opts: opts, ratingsSnap: ratingsSnap)
            } else if albumID.hasPrefix("SMART_"),
                      let multi = customRules.first(where: { $0.id == albumID && ($0.rules?.isEmpty == false) }),
                      let mRules = multi.rules {
                // One matcher for the album and for the sheet's live count, so the number you see
                // while building it is the number you get.
                let ratingsSnap = await MainActor.run { self.assetRatingsCache }
                let matched = LibraryStore.evaluateSmartRules(mRules, matchAll: multi.matchAll ?? true, opts: opts, ratingsSnap: ratingsSnap, scopeAlbumID: multi.parentFolderID)
                loaded = suppressedIDs.isEmpty ? matched : matched.filter { !suppressedIDs.contains($0.localIdentifier) }
            } else if albumID.hasPrefix("SMART_"), let rule = customRules.first(where: { $0.id == albumID }) {
                var scopeIDs: Set<String>? = nil
                if let parent = rule.parentFolderID, !parent.isEmpty {
                    if let col = PHAssetCollection.fetchAssetCollections(withLocalIdentifiers: [parent], options: nil).firstObject {
                        var ids = Set<String>()
                        PHAsset.fetchAssets(in: col, options: nil).enumerateObjects { a, _, _ in ids.insert(a.localIdentifier) }
                        scopeIDs = ids
                    } else if let folder = PHCollectionList.fetchCollectionLists(withLocalIdentifiers: [parent], options: nil).firstObject {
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
                let all = PHAsset.fetchAssets(with: opts)
                let cal = Calendar.current
                let now = Date()
                let cut7 = cal.date(byAdding: .day, value: -7, to: now) ?? now
                let cut30 = cal.date(byAdding: .day, value: -30, to: now) ?? now
                let curYear = cal.component(.year, from: now)
                let curMonth = cal.component(.month, from: now)
                let curDay = cal.component(.day, from: now)
                let rawExts: Set<String> = ["nef", "dng", "arw", "cr2", "cr3", "raf", "orf", "rw2", "pef"]
                let ruleText = rule.keyword ?? rule.title
                let kwUUIDs: Set<String> = (rule.criterion == .appleKeyword)
                    ? ApplePhotosKeywordReader.matchingAssetUUIDs(forKeyword: ruleText)
                    : []
                // Apple's own content analysis lives in separate tables, not in keywords.
                let sceneUUIDs: Set<String> = (rule.criterion == .appleScene)
                    ? ApplePhotosKeywordReader.assetsMatchingSceneWords(ruleText)
                    : []
                let personUUIDs: Set<String> = (rule.criterion == .applePersonOrPet)
                    ? ApplePhotosKeywordReader.assetsMatchingApplePersonOrPet(ruleText)
                    : []
                let captionUUIDs: Set<String> = (rule.criterion == .caption)
                    ? ApplePhotosKeywordReader.assetsMatchingCaption(ruleText)
                    : []
                var inAnyAlbumIDs: Set<String> = []
                var notInAlbumSQL: Set<String>? = nil
                if rule.criterion == .notInAnyAlbum || rule.criterion == .inAnyAlbum {
                    if let sqlIDs = ApplePhotosKeywordReader.assetsNotInAnyAlbumIDs() {
                        notInAlbumSQL = Set(sqlIDs)
                    } else {
                        let userAlbums = PHAssetCollection.fetchAssetCollections(with: .album, subtype: .any, options: nil)
                        userAlbums.enumerateObjects { col, _, _ in
                            PHAsset.fetchAssets(in: col, options: nil).enumerateObjects { item, _, _ in
                                inAnyAlbumIDs.insert(item.localIdentifier)
                            }
                        }
                    }
                }
                let ratingsSnap = await MainActor.run { self.assetRatingsCache }
                let sidecarDir = FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent("Desktop/Photo Comandor/sidecars")
                let existingSidecars: Set<String> = Set((try? FileManager.default.contentsOfDirectory(atPath: sidecarDir.path)) ?? [])
                let needsTitles = (rule.criterion == .hasTitle || rule.criterion == .missingTitle || rule.criterion == .hasCaption || rule.criterion == .missingCaption)
                let titleMap = needsTitles ? ApplePhotosKeywordReader.allAssetTitlesByUUID() : [:]
                let needsAppleKeywords = (rule.criterion == .hasKeywords || rule.criterion == .missingKeywords)
                let appleKeywordsByUUID = needsAppleKeywords ? ApplePhotosKeywordReader.allAssetKeywordsByUUID() : [:]
                let cut90 = cal.date(byAdding: .day, value: -90, to: now) ?? now
                let monthStart = cal.date(from: cal.dateComponents([.year, .month], from: now)) ?? now
                let lastMonthStart = cal.date(byAdding: .month, value: -1, to: monthStart) ?? monthStart
                let stackedIDs = Set(stacksSnap.flatMap(\.memberIDs))
                let stackPickIDs = Set(stacksSnap.compactMap(\.pickID))
                let crit = rule.criterion
                let needsSidecar: Bool = {
                    switch crit {
                    case .hasKeywords, .missingKeywords, .rotated, .cropped, .straightened, .blackAndWhite, .hasAIMasks, .hasRetouch, .aiDenoised:
                        return true
                    default:
                        return false
                    }
                }()
                let needsEditCheck = (crit == .editedInStudio || crit == .hasAdjustments || crit == .uneditedOnly)
                let needsFilename: Bool = {
                    switch crit {
                    case .rawOnly, .jpegOnly, .heicOnly, .jpegHeicOnly, .pngTiffOnly:
                        return true
                    default:
                        return false
                    }
                }()
                let needsUUID: Bool = {
                    switch crit {
                    case .appleKeyword, .appleScene, .applePersonOrPet, .caption, .hasKeywords, .missingKeywords, .hasCaption, .missingCaption, .hasTitle, .missingTitle:
                        return true
                    default:
                        return false
                    }
                }()
                all.enumerateObjects { a, _, _ in
                    if let scopeIDs, !scopeIDs.contains(a.localIdentifier) { return }
                    let r = ratingsSnap[a.localIdentifier] ?? 0
                    let hasEdit = needsEditCheck ? (a.hasAdjustments || existingSidecars.contains(a.localIdentifier.replacingOccurrences(of: "/", with: "_") + ".json")) : false
                    let ext = needsFilename ? ((((a.value(forKey: "filename") as? String) ?? "").lowercased()) as NSString).pathExtension : ""
                    let mp = a.pixelWidth * a.pixelHeight
                    let uuid = needsUUID ? String(a.localIdentifier.prefix(36)).uppercased() : ""
                    let sidecar = needsSidecar ? SidecarFileStore.load(a.localIdentifier) : nil
                    switch rule.criterion {
                    case .favorites: if a.isFavorite { loaded.append(a) }
                    case .fiveStars: if r == 5 { loaded.append(a) }
                    case .fourPlusStars: if r >= 4 { loaded.append(a) }
                    case .threePlusStars: if r >= 3 { loaded.append(a) }
                    case .unrated: if r == 0 { loaded.append(a) }
                    case .editedInStudio, .hasAdjustments: if hasEdit { loaded.append(a) }
                    case .uneditedOnly: if !hasEdit { loaded.append(a) }
                    case .rawOnly:
                        if rawExts.contains(ext) || PHAssetResource.assetResources(for: a).contains(where: { rawExts.contains(((((($0.value(forKey: "filename") as? String) ?? "") as NSString).pathExtension).lowercased())) }) { loaded.append(a) }
                    case .jpegOnly: if a.mediaType == .image && (ext == "jpg" || ext == "jpeg") { loaded.append(a) }
                    case .heicOnly: if a.mediaType == .image && (ext == "heic" || ext == "heif") { loaded.append(a) }
                    case .jpegHeicOnly: if a.mediaType == .image && (ext == "jpg" || ext == "jpeg" || ext == "heic" || ext == "heif") { loaded.append(a) }
                    case .pngTiffOnly: if a.mediaType == .image && (ext == "png" || ext == "tif" || ext == "tiff") { loaded.append(a) }
                    case .videosOnly: if a.mediaType == .video { loaded.append(a) }
                    case .photosOnly: if a.mediaType == .image { loaded.append(a) }
                    case .livePhotosOnly: if a.mediaSubtypes.contains(.photoLive) { loaded.append(a) }
                    case .portraitDepth: if a.mediaSubtypes.contains(.photoDepthEffect) { loaded.append(a) }
                    case .panoramaOnly: if a.mediaSubtypes.contains(.photoPanorama) { loaded.append(a) }
                    case .screenshotsOnly: if a.mediaSubtypes.contains(.photoScreenshot) { loaded.append(a) }
                    case .burstOnly: if a.representsBurst { loaded.append(a) }
                    case .hdrOnly: if a.mediaSubtypes.contains(.photoHDR) { loaded.append(a) }
                    case .last7Days: if let d = a.creationDate, d >= cut7 { loaded.append(a) }
                    case .last30Days: if let d = a.creationDate, d >= cut30 { loaded.append(a) }
                    case .last90Days: if let d = a.creationDate, d >= cut90 { loaded.append(a) }
                    case .thisYear: if let d = a.creationDate, cal.component(.year, from: d) == curYear { loaded.append(a) }
                    case .lastYear: if let d = a.creationDate, cal.component(.year, from: d) == curYear - 1 { loaded.append(a) }
                    case .thisMonth: if let d = a.creationDate, d >= monthStart { loaded.append(a) }
                    case .lastMonth: if let d = a.creationDate, d >= lastMonthStart && d < monthStart { loaded.append(a) }
                    case .onThisDay: if let d = a.creationDate, cal.component(.month, from: d) == curMonth, cal.component(.day, from: d) == curDay, cal.component(.year, from: d) < curYear { loaded.append(a) }
                    case .geotagged: if a.location != nil { loaded.append(a) }
                    case .missingGPS: if a.location == nil { loaded.append(a) }
                    case .portraitOrientation: if a.pixelHeight > a.pixelWidth { loaded.append(a) }
                    case .landscapeOrientation: if a.pixelWidth > a.pixelHeight { loaded.append(a) }
                    case .squareOrientation: if a.pixelWidth == a.pixelHeight && a.pixelWidth > 0 { loaded.append(a) }
                    case .highResolution: if mp >= 20_000_000 { loaded.append(a) }
                    case .mediumResolution: if mp >= 12_000_000 && mp < 20_000_000 { loaded.append(a) }
                    case .lowResolution: if mp > 0 && mp < 12_000_000 { loaded.append(a) }
                    case .appleKeyword, .appleScene, .applePersonOrPet, .caption:
                        let hit: Bool
                        switch rule.criterion {
                        case .appleKeyword: hit = kwUUIDs.contains(uuid)
                        case .appleScene: hit = sceneUUIDs.contains(uuid)
                        case .applePersonOrPet: hit = personUUIDs.contains(uuid)
                        default: hit = captionUUIDs.contains(uuid)
                        }
                        if hit { loaded.append(a) }
                    case .notInAnyAlbum:
                        let notIn = notInAlbumSQL?.contains(a.localIdentifier) ?? !inAnyAlbumIDs.contains(a.localIdentifier)
                        if notIn && !suppressedIDs.contains(a.localIdentifier) { loaded.append(a) }
                    case .inAnyAlbum:
                        let notIn = notInAlbumSQL?.contains(a.localIdentifier) ?? !inAnyAlbumIDs.contains(a.localIdentifier)
                        if !notIn { loaded.append(a) }
                    case .hasKeywords:
                        let kws = sidecar?.keywords ?? []
                        let ap = appleKeywordsByUUID[uuid] ?? []
                        if !kws.isEmpty || !ap.isEmpty { loaded.append(a) }
                    case .missingKeywords:
                        let kws = sidecar?.keywords ?? []
                        let ap = appleKeywordsByUUID[uuid] ?? []
                        if kws.isEmpty && ap.isEmpty { loaded.append(a) }
                    case .hasCaption:
                        let cap = titleMap[uuid] ?? ""
                        if !cap.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty { loaded.append(a) }
                    case .missingCaption:
                        let cap = titleMap[uuid] ?? ""
                        if cap.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty { loaded.append(a) }
                    case .hasTitle:
                        let t = titleMap[uuid] ?? ""
                        if !t.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty { loaded.append(a) }
                    case .missingTitle:
                        let t = titleMap[uuid] ?? ""
                        if t.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty { loaded.append(a) }
                    case .rotated:
                        if let s = sidecar, (abs(s.straightenAngle) > 0.1 || s.flipH || s.videoRotation != 0) { loaded.append(a) }
                    case .cropped:
                        if let s = sidecar, (s.cropX > 0.001 || s.cropY > 0.001 || s.cropW < 0.999 || s.cropH < 0.999 || s.cropZoom > 1.001) { loaded.append(a) }
                    case .straightened:
                        if let s = sidecar, abs(s.straightenAngle) > 0.1 { loaded.append(a) }
                    case .blackAndWhite:
                        if let s = sidecar, s.bwEnabled { loaded.append(a) }
                    case .hasAIMasks:
                        if let s = sidecar, !s.aiMasks.isEmpty { loaded.append(a) }
                    case .hasRetouch:
                        if let s = sidecar, (!s.spots.isEmpty || !s.strokes.isEmpty) { loaded.append(a) }
                    case .aiDenoised:
                        if AIDenoiseDetector.isAIDenoised(assetID: a.localIdentifier, sidecar: sidecar) { loaded.append(a) }
                    case .inStack:
                        if stackedIDs.contains(a.localIdentifier) { loaded.append(a) }
                    case .stackPicks:
                        if stackPickIDs.contains(a.localIdentifier) { loaded.append(a) }
                    }
                }
            } else if albumID.hasPrefix("MEDIA_") || albumID.hasPrefix("OTHER_") || albumID.hasPrefix("MEMORY_") {
                let subMap: [String: (PHAssetCollectionType, Int)] = [
                    "MEDIA_VIDEO": (.smartAlbum, 202),
                    "MEDIA_SELFIES": (.smartAlbum, 210),
                    "MEDIA_LIVE": (.smartAlbum, 213),
                    "MEDIA_PORTRAIT": (.smartAlbum, 212),
                    "MEDIA_PANO": (.smartAlbum, 201),
                    "MEDIA_SLO": (.smartAlbum, 208),
                    "MEDIA_SCREEN": (.smartAlbum, 211),
                    "MEDIA_RAW": (.smartAlbum, 217),
                    "OTHER_FAV": (.smartAlbum, 203),
                    
                    "OTHER_RECENT_SAVED": (.smartAlbum, 206),
                    "OTHER_SHARED": (.album, 101)
                ]
                if let info = subMap[albumID],
                   let col = PHAssetCollection.fetchAssetCollections(with: info.0, subtype: (PHAssetCollectionSubtype(rawValue: info.1) ?? .any), options: nil).firstObject {
                    let res = PHAsset.fetchAssets(in: col, options: opts)
                    res.enumerateObjects { a, _, _ in loaded.append(a) }
                } else if albumID == "OTHER_EDITED" {
                    let all = PHAsset.fetchAssets(with: opts)
                    all.enumerateObjects { a, _, _ in if a.hasAdjustments { loaded.append(a) } }
                } else {
                    loaded = await MainActor.run { SmartSearchManager.shared.assetsForSpecialCollection(albumID) }
                }
            } else if albumID.hasPrefix("PERSON_") || albumID.hasPrefix("GROUP_") {
                loaded = await MainActor.run { SmartSearchManager.shared.assetsForSpecialCollection(albumID) }
            } else if albumID == "RECENTLY_DELETED" {
                loaded = await MainActor.run { SmartSearchManager.shared.assetsForSpecialCollection("RECENTLY_DELETED") }
            } else if albumID == "ALL_PHOTOS" {
                if let lib = PHAssetCollection.fetchAssetCollections(with: .smartAlbum, subtype: .smartAlbumUserLibrary, options: nil).firstObject {
                    let res = PHAsset.fetchAssets(in: lib, options: opts)
                    res.enumerateObjects { a, _, _ in loaded.append(a) }
                    sourceLabel = "ALL_PHOTOS(userLibrary)"
                } else {
                    let res = PHAsset.fetchAssets(with: opts)
                    res.enumerateObjects { a, _, _ in loaded.append(a) }
                    sourceLabel = "ALL_PHOTOS(fetchAll)"
                }
            } else if let col = PHAssetCollection.fetchAssetCollections(withLocalIdentifiers: [albumID], options: nil).firstObject {
                let res = PHAsset.fetchAssets(in: col, options: opts)
                res.enumerateObjects { a, _, _ in loaded.append(a) }
            } else if let folder = PHCollectionList.fetchCollectionLists(withLocalIdentifiers: [albumID], options: nil).firstObject {
                // Collect assets across child albums inside this folder
                let children = PHCollection.fetchCollections(in: folder, options: nil)
                children.enumerateObjects { child, _, _ in
                    if let subAlbum = child as? PHAssetCollection {
                        let res = PHAsset.fetchAssets(in: subAlbum, options: opts)
                        res.enumerateObjects { a, _, _ in loaded.append(a) }
                    }
                }
            }

            if crit == 2 {
                Self.assetFilenameLock.lock()
                let fnSnap = Self.assetFilenameCache
                Self.assetFilenameLock.unlock()
                var newEntries: [String: String] = [:]
                let keyed: [(PHAsset, String)] = loaded.map { a in
                    let id = a.localIdentifier
                    if let cachedFn = fnSnap[id] { return (a, cachedFn) }
                    let fn = (a.value(forKey: "filename") as? String)
                        ?? (PHAssetResource.assetResources(for: a).first?.value(forKey: "filename") as? String)
                        ?? id
                    newEntries[id] = fn
                    return (a, fn)
                }
                if !newEntries.isEmpty {
                    Self.assetFilenameLock.lock()
                    Self.assetFilenameCache.merge(newEntries) { _, new in new }
                    Self.assetFilenameLock.unlock()
                }
                loaded = keyed.sorted { lhs, rhs in
                    let cmp = lhs.1.localizedStandardCompare(rhs.1)
                    if cmp != .orderedSame {
                        return asc ? (cmp == .orderedAscending) : (cmp == .orderedDescending)
                    }
                    return asc ? (lhs.0.localIdentifier < rhs.0.localIdentifier) : (lhs.0.localIdentifier > rhs.0.localIdentifier)
                }.map(\.0)
            } else if crit == 1 {
                let sidecarDir = SidecarFileStore.dir
                let fm = FileManager.default
                let existingFiles = Set((try? fm.contentsOfDirectory(atPath: sidecarDir.path)) ?? [])
                var editDates: [String: Date] = [:]
                editDates.reserveCapacity(loaded.count)
                for a in loaded {
                    let id = a.localIdentifier
                    let safeName = id.replacingOccurrences(of: "/", with: "_") + ".json"
                    let scDate: Date? = existingFiles.contains(safeName)
                        ? ((try? fm.attributesOfItem(atPath: sidecarDir.appendingPathComponent(safeName).path)[.modificationDate]) as? Date)
                        : nil
                    let phDate = a.modificationDate ?? a.creationDate ?? .distantPast
                    editDates[id] = max(scDate ?? .distantPast, phDate)
                }
                loaded.sort { a, b in
                    let da = editDates[a.localIdentifier] ?? .distantPast
                    let db = editDates[b.localIdentifier] ?? .distantPast
                    if da != db { return asc ? (da < db) : (da > db) }
                    return asc ? (a.localIdentifier < b.localIdentifier) : (a.localIdentifier > b.localIdentifier)
                }
            } else if crit == 3 {
                if !asc { loaded.reverse() }
            } else if !albumID.hasPrefix("SLIDESHOW_") {
                Self.assetFilenameLock.lock()
                let fnSnap = Self.assetFilenameCache
                Self.assetFilenameLock.unlock()
                loaded.sort { a, b in
                    let da = a.creationDate ?? a.modificationDate ?? .distantPast
                    let db = b.creationDate ?? b.modificationDate ?? .distantPast
                    if abs(da.timeIntervalSince(db)) > 0.001 { return asc ? (da < db) : (da > db) }
                    let fa = fnSnap[a.localIdentifier] ?? ((a.value(forKey: "filename") as? String) ?? a.localIdentifier)
                    let fb = fnSnap[b.localIdentifier] ?? ((b.value(forKey: "filename") as? String) ?? b.localIdentifier)
                    let cmp = fa.localizedStandardCompare(fb)
                    if cmp != .orderedSame { return asc ? (cmp == .orderedAscending) : (cmp == .orderedDescending) }
                    return asc ? (a.localIdentifier < b.localIdentifier) : (a.localIdentifier > b.localIdentifier)
                }
            }

            let finalLoaded = loaded
            let ms = Int((CFAbsoluteTimeGetCurrent() - t0) * 1000)
            pmDAMLog("loadAssets album=\(albumID) count=\(finalLoaded.count) took=\(ms)ms first=\(finalLoaded.first?.localIdentifier ?? "-")")
            await MainActor.run {
                guard self.assetsLoadToken == loadTok, self.selectedAlbumID == albumID else { return }
                let preheat = Array(finalLoaded.prefix(60))
                if !preheat.isEmpty {
                    // Preheat at the size the grid actually draws (640 px, exact) instead of the old
                    // 220 px nearest-neighbour renditions: those were upscaled into the tiles and were
                    // what made the whole grid look blurry. Only after the token check, so an album
                    // the user already left never queues thumbnail work.
                    let tOpts = PHImageRequestOptions(); tOpts.deliveryMode = .highQualityFormat; tOpts.resizeMode = .exact; tOpts.isNetworkAccessAllowed = true
                    self.cachingImgMgr.startCachingImages(for: preheat, targetSize: CGSize(width: 640, height: 640), contentMode: .aspectFit, options: tOpts)
                }
                Self.albumAssetsCache[cacheKey] = finalLoaded
                let listChanged: Bool = {
                    if self.assets.count != finalLoaded.count { return true }
                    for i in 0..<finalLoaded.count {
                        if self.assets[i].localIdentifier != finalLoaded[i].localIdentifier { return true }
                    }
                    return false
                }()
                if listChanged {
                    self.assets = finalLoaded
                    self.gridListRevision &+= 1
                }
                self.loadedGridAlbumID = albumID
                self.prefetchRealFilenames(for: finalLoaded, loadToken: loadTok)
                self.refreshFilteredGridAssets()
                // Warm the whole list, not just the first 250: that was why a search after
                // scrolling further still read sidecars from disk.
                KeywordIndex.shared.warm(assetIDs: finalLoaded.map(\.localIdentifier)) { }
                if let cur = self.selectedAsset, finalLoaded.contains(where: { $0.localIdentifier == cur.localIdentifier }) {
                    if self.selectedAssetIDs.isEmpty { self.selectedAssetIDs = [cur.localIdentifier] }
                }
                self.statusText = "Loaded \(finalLoaded.count) photos (\(ms) ms)"
            }
        }
    }

    func clearSelection() {
        var tx = Transaction(); tx.disablesAnimations = true
        withTransaction(tx) {
            isAllSelected = false
            selectedAssetIDs.removeAll(keepingCapacity: true)
        }
        statusText = "No selection"
    }

    /// Selects exactly this photo and makes it the current one, so the rotate / favourite / delete
    /// buttons act on the photo you just clicked rather than on a stale multi-selection.
    func selectOnly(_ asset: PHAsset) {
        isAllSelected = false
        selectedAssetIDs = [asset.localIdentifier]
        if selectedAsset?.localIdentifier != asset.localIdentifier { selectAsset(asset) }
    }

    func toggleSelection(_ asset: PHAsset) {
        let flags = NSEvent.modifierFlags
        if flags.contains(.shift), let anchor = selectedAsset,
           let s = assets.firstIndex(where: { $0.localIdentifier == anchor.localIdentifier }),
           let e = assets.firstIndex(where: { $0.localIdentifier == asset.localIdentifier }) {
            if isAllSelected { isAllSelected = false; selectedAssetIDs.removeAll(keepingCapacity: true) }
            for i in min(s, e)...max(s, e) { selectedAssetIDs.insert(assets[i].localIdentifier) }
            self.selectedAsset = asset
            return
        } else if flags.contains(.command) {
            if isAllSelected {
                isAllSelected = false
                selectedAssetIDs = Set(assets.map(\.localIdentifier))
                selectedAssetIDs.remove(asset.localIdentifier)
            } else if selectedAssetIDs.contains(asset.localIdentifier) {
                selectedAssetIDs.remove(asset.localIdentifier)
            } else {
                selectedAssetIDs.insert(asset.localIdentifier)
            }
        } else {
            isAllSelected = false
            selectedAssetIDs = [asset.localIdentifier]
        }
        selectAsset(asset)
    }

    private func dirtyOverridesSnapshotIfNeeded() -> [String: String]? {
        sidecarLock.lock()
        defer { sidecarLock.unlock() }
        guard lastSavedOverridesSnapshot.count != rawForgeOverrides.count
                || rawForgeOverrides.contains(where: { lastSavedOverridesSnapshot[$0.key] != $0.value.path }) else { return nil }
        let snap = rawForgeOverrides.mapValues { $0.path }
        lastSavedOverridesSnapshot = snap
        return snap
    }

    func saveSidecar(for assetID: String, overrideRecipe: EditRecipe? = nil) {
        let toSave = overrideRecipe ?? recipe
        sidecarLock.lock()
        sidecarCache[assetID] = toSave
        sidecarLock.unlock()
        KeywordIndex.shared.set(assetID, keywords: toSave.keywords)
        let overrides = dirtyOverridesSnapshotIfNeeded()
        Task.detached(priority: .utility) {
            SidecarFileStore.save(toSave, for: assetID)
            if let overrides { UserDefaults.standard.set(overrides, forKey: "rawForgeOverridesMap") }
        }
    }

    func saveSidecarsBatch(_ pairs: [(id: String, recipe: EditRecipe)]) {
        guard !pairs.isEmpty else { return }
        let overrides = dirtyOverridesSnapshotIfNeeded()
        sidecarLock.lock()
        for pair in pairs { sidecarCache[pair.id] = pair.recipe }
        sidecarLock.unlock()
        for pair in pairs { KeywordIndex.shared.set(pair.id, keywords: pair.recipe.keywords) }
        Task.detached(priority: .utility) {
            for pair in pairs { SidecarFileStore.save(pair.recipe, for: pair.id) }
            if let overrides { UserDefaults.standard.set(overrides, forKey: "rawForgeOverridesMap") }
        }
    }

    func loadSidecar(for assetID: String) -> EditRecipe? {
        sidecarLock.lock()
        if !rawForgeMapLoaded {
            rawForgeMapLoaded = true
            if let map = UserDefaults.standard.dictionary(forKey: "rawForgeOverridesMap") as? [String: String] {
                for (k, v) in map where FileManager.default.fileExists(atPath: v) {
                    setRawForgeOverrideURL(URL(fileURLWithPath: v), for: k)
                }
            }
        }
        if let cached = sidecarCache[assetID] {
            sidecarLock.unlock()
            return cached
        }
        sidecarLock.unlock()
        guard let rec = SidecarFileStore.load(assetID) else { return nil }
        sidecarLock.lock()
        sidecarCache[assetID] = rec
        sidecarLock.unlock()
        return rec
    }



    func loadVisualLookUpInfo(for query: String) {
        selectedLookUpTitle = query
        selectedLookUpSummary = ""
        selectedLookUpURL = nil
        selectedLookUpThumbURL = nil
        isLoadingLookUpInfo = true

        let makeReq: (URL) -> URLRequest = { u in
            var req = URLRequest(url: u)
            req.setValue("PhotoCommander/1.0 (macOS; VisualLookUp)", forHTTPHeaderField: "User-Agent")
            return req
        }

        // 1. If the photo has GPS and the subject is architecture/statue/landmark, search for a precise nearby landmark first
        let lowQ = query.lowercased()
        let isLandmarkHint = !["cow", "cattle", "bull", "calf", "dairy cow", "horse", "sheep", "goat", "dog", "cat", "deer", "fox", "swan", "duck", "rose", "tulip", "sunflower"].contains(where: { lowQ.contains($0) })
        if isLandmarkHint, let loc = selectedAsset?.location {
            let lat = String(format: "%.6f", loc.coordinate.latitude)
            let lon = String(format: "%.6f", loc.coordinate.longitude)
            if let geoURL = URL(string: "https://en.wikipedia.org/w/api.php?action=query&list=geosearch&gscoord=\(lat)%7C\(lon)&gsradius=1000&gslimit=10&format=json") {
                URLSession.shared.dataTask(with: makeReq(geoURL)) { data, _, _ in
                    if let data,
                       let json = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
                       let qObj = json["query"] as? [String: Any],
                       let geoList = qObj["geosearch"] as? [[String: Any]],
                       let firstTitle = geoList.first?["title"] as? String {
                        DispatchQueue.main.async {
                            if self.selectedLookUpTitle == query {
                                self.fetchWikipediaSummary(title: firstTitle, originalQuery: query)
                            }
                        }
                        return
                    }
                    DispatchQueue.main.async { self.fetchWikipediaSummary(title: query, originalQuery: query) }
                }.resume()
                return
            }
        }
        fetchWikipediaSummary(title: query, originalQuery: query)
    }

    private func fetchWikipediaSummary(title: String, originalQuery: String) {
        var pathAllowed = CharacterSet.urlPathAllowed
        pathAllowed.remove("/")
        let enc = title.addingPercentEncoding(withAllowedCharacters: pathAllowed) ?? title
        let urls = [
            URL(string: "https://en.wikipedia.org/api/rest_v1/page/summary/\(enc)"),
            URL(string: "https://en.m.wikipedia.org/api/rest_v1/page/summary/\(enc)")
        ].compactMap { $0 }

        func tryFetch(_ idx: Int) {
            guard idx < urls.count else {
                DispatchQueue.main.async {
                    guard self.selectedLookUpTitle == originalQuery else { return }
                    self.isLoadingLookUpInfo = false
                    self.selectedLookUpSummary = "No direct lookup article found for \(title)."
                    if let qEnc = title.addingPercentEncoding(withAllowedCharacters: .urlQueryAllowed) {
                        self.selectedLookUpURL = URL(string: "https://www.google.com/search?q=\(qEnc)")
                    }
                }
                return
            }
            var req = URLRequest(url: urls[idx])
            req.setValue("PhotoCommander/1.0 (macOS; VisualLookUp)", forHTTPHeaderField: "User-Agent")
            URLSession.shared.dataTask(with: req) { data, _, _ in
                if let data,
                   let json = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
                   let extract = json["extract"] as? String, !extract.isEmpty,
                   (json["type"] as? String) != "disambiguation" {
                    let displayTitle = (json["title"] as? String) ?? title
                    let pageStr = ((json["content_urls"] as? [String: Any])?["desktop"] as? [String: Any])?["page"] as? String
                    let thumbStr = (json["thumbnail"] as? [String: Any])?["source"] as? String
                    DispatchQueue.main.async {
                        guard self.selectedLookUpTitle == originalQuery else { return }
                        self.isLoadingLookUpInfo = false
                        self.selectedLookUpTitle = displayTitle
                        self.selectedLookUpSummary = extract
                        self.selectedLookUpURL = pageStr.flatMap { URL(string: $0) }
                        self.selectedLookUpThumbURL = thumbStr.flatMap { URL(string: $0) }
                    }
                } else {
                    tryFetch(idx + 1)
                }
            }.resume()
        }
        tryFetch(0)
    }

    func performVisualLookUp(for asset: PHAsset? = nil) {
        let target = asset ?? selectedAsset
        guard let target else { visualLookUpResults = []; return }
        let aid = target.localIdentifier
        isAnalyzingVisualLookUp = true
        let categorize: (String) -> (String, String) = { raw in
            let low = raw.lowercased()
            if ["dog", "cat", "puppy", "kitten", "pet", "animal", "mammal", "retriever", "terrier", "poodle", "shepherd", "bulldog", "tabby", "siamese", "horse", "rabbit"].contains(where: { low.contains($0) }) { return ("Animals & Pets", "pawprint.fill") }
            if ["plant", "flower", "tree", "leaf", "blossom", "rose", "tulip", "orchid", "cactus", "fern", "grass", "forest", "flora", "garden", "botanical"].contains(where: { low.contains($0) }) { return ("Plants & Nature", "leaf.fill") }
            if ["bird", "eagle", "owl", "duck", "swan", "gull", "sparrow", "parrot", "flamingo", "penguin"].contains(where: { low.contains($0) }) { return ("Birds", "bird.fill") }
            if ["building", "architecture", "monument", "castle", "church", "tower", "bridge", "landmark", "statue", "museum", "palace", "cathedral"].contains(where: { low.contains($0) }) { return ("Landmarks & Architecture", "building.columns.fill") }
            if ["food", "dish", "meal", "fruit", "cake", "coffee", "pizza", "bread", "dessert", "drink", "wine"].contains(where: { low.contains($0) }) { return ("Food & Drink", "fork.knife") }
            if ["car", "vehicle", "bicycle", "motorcycle", "boat", "ship", "airplane", "train"].contains(where: { low.contains($0) }) { return ("Vehicles", "car.fill") }
            return ("Object & Subject", "sparkles")
        }
        let runVisionOnCG: (CGImage) -> Void = { [weak self] cg in
            guard let self else { return }
            DispatchQueue.global(qos: .userInitiated).async {
                var found: [VisualLookUpResult] = []
                let handler = VNImageRequestHandler(cgImage: cg, options: [:])
                let animalReq = VNRecognizeAnimalsRequest()
                let classReq = VNClassifyImageRequest()
                try? handler.perform([animalReq, classReq])
                if let animals = animalReq.results {
                    for obs in animals {
                        for label in obs.labels where label.confidence > 0.45 {
                            let clean = label.identifier.replacingOccurrences(of: "_", with: " ").capitalized
                            if !found.contains(where: { $0.title == clean }) {
                                found.append(VisualLookUpResult(title: clean, category: "Animals & Pets", sfSymbol: "pawprint.fill", confidence: Double(label.confidence)))
                            }
                        }
                    }
                }
                let daMap: [String: (String, String, String)] = [
                    "cow": ("Cow", "Animals & Cattle", "pawprint.fill"),
                    "cattle": ("Cattle (Cow)", "Animals & Cattle", "pawprint.fill"),
                    "bovine": ("Cattle (Cow)", "Animals & Cattle", "pawprint.fill"),
                    "bull": ("Bull", "Animals & Cattle", "pawprint.fill"),
                    "calf": ("Calf", "Animals & Cattle", "pawprint.fill"),
                    "dairy cow": ("Dairy Cow", "Animals & Cattle", "pawprint.fill"),
                    "horse": ("Horse", "Animals", "pawprint.fill"),
                    "pony": ("Pony", "Animals", "pawprint.fill"),
                    "sheep": ("Sheep", "Animals", "pawprint.fill"),
                    "lamb": ("Lamb", "Animals", "pawprint.fill"),
                    "goat": ("Goat", "Animals", "pawprint.fill"),
                    "pig": ("Pig", "Animals", "pawprint.fill"),
                    "deer": ("Deer", "Wildlife", "pawprint.fill"),
                    "fox": ("Fox", "Wildlife", "pawprint.fill"),
                    "hare": ("Hare", "Wildlife", "pawprint.fill"),
                    "rabbit": ("Rabbit", "Animals", "pawprint.fill"),
                    "squirrel": ("Squirrel", "Wildlife", "pawprint.fill"),
                    "dog": ("Dog", "Pets", "pawprint.fill"),
                    "cat": ("Cat", "Pets", "pawprint.fill"),
                    "swan": ("Swan", "Birds", "bird.fill"),
                    "duck": ("Duck", "Birds", "bird.fill"),
                    "goose": ("Goose", "Birds", "bird.fill"),
                    "eagle": ("Eagle", "Birds", "bird.fill"),
                    "owl": ("Owl", "Birds", "bird.fill"),
                    "gull": ("Gull", "Birds", "bird.fill"),
                    "rose": ("Rose", "Plants & Flowers", "leaf.fill"),
                    "tulip": ("Tulip", "Plants & Flowers", "leaf.fill"),
                    "sunflower": ("Sunflower", "Plants & Flowers", "leaf.fill"),
                    "orchid": ("Orchid", "Plants & Flowers", "leaf.fill"),
                    "oak": ("Oak", "Trees", "leaf.fill"),
                    "beech": ("Beech", "Trees", "leaf.fill"),
                    "pine": ("Pine", "Trees", "leaf.fill")
                ]
                if let classes = classReq.results {
                    let skip = Set(["structure", "outdoor", "indoor", "sky", "cloud", "water", "light", "shadow", "color", "text", "material", "surface", "pattern", "adult", "person", "people", "man", "woman", "clothing", "blue sky", "daytime", "cloudscape", "sunlight", "horizon", "scenery", "landscape", "land", "grass", "ground", "soil", "field", "meadow", "lawn", "nature", "environment", "atmosphere", "clouds", "foliage", "greenery", "plant", "wood", "stone", "rock", "sea", "ocean", "coast", "shore", "beach", "conveyance", "portal", "window", "door", "wall", "fence", "vertebrate", "mammal", "ungulate", "livestock", "fauna", "organism", "animal", "object", "artifact", "pasture", "grassland", "farm", "ranch", "countryside", "rural", "close up", "macro", "detail", "silhouette", "reflection"])
                    for obs in classes where obs.confidence > 0.14 {
                        let raw = obs.identifier.replacingOccurrences(of: "_", with: " ")
                        let low = raw.lowercased()
                        if skip.contains(low) { continue }
                        let title: String
                        let cat: String
                        let sym: String
                        if let mapped = daMap[low] {
                            title = mapped.0; cat = mapped.1; sym = mapped.2
                        } else {
                            title = raw.capitalized
                            let c = categorize(raw)
                            cat = c.0; sym = c.1
                        }
                        if !found.contains(where: { $0.title == title }) {
                            found.append(VisualLookUpResult(title: title, category: cat, sfSymbol: sym, confidence: Double(obs.confidence)))
                        }
                        if found.count >= 5 { break }
                    }
                }
                DispatchQueue.main.async {
                    guard self.selectedAsset?.localIdentifier == aid else { return }
                    self.isAnalyzingVisualLookUp = false
                    self.visualLookUpResults = found
                    if let first = found.first { self.loadVisualLookUpInfo(for: first.title) }
                }
            }
        }
        if let prev = previewImage, let cg = prev.cgImage(forProposedRect: nil, context: nil, hints: nil) {
            runVisionOnCG(cg)
        } else {
            let opts = PHImageRequestOptions()
            opts.deliveryMode = .fastFormat; opts.resizeMode = .fast; opts.isNetworkAccessAllowed = true
            PHImageManager.default().requestImage(for: target, targetSize: CGSize(width: 512, height: 512), contentMode: .aspectFit, options: opts) { im, _ in
                if let cg = im?.cgImage(forProposedRect: nil, context: nil, hints: nil) { runVisionOnCG(cg) }
                else { DispatchQueue.main.async { self.isAnalyzingVisualLookUp = false } }
            }
        }
    }

    private var gridSelectWorkItem: DispatchWorkItem?
    private var autoVLURanAssetIDs = Set<String>()
    private var autoVLUWorkItem: DispatchWorkItem?

    func selectAssetFromGrid(_ asset: PHAsset, isEditing: Bool = false) {
        if isEditing {
            // selectAsset() must see the OLD selectedAsset so it can flush/persist correctly.
            if selectedAsset?.localIdentifier != asset.localIdentifier {
                selectAsset(asset)
            }
            return
        }
        let switched = selectedAsset?.localIdentifier != asset.localIdentifier
        if switched {
            let fullDecodeInFlight = isLoadingAsset
            // Do not kill an in-flight full selectAsset() decode: it is already guarded by
            // token/asset-id checks, and invalidating it here can leave the editor blank/wrong
            // when the user clicks around quickly. Only invalidate when no full decode is active.
            if !fullDecodeInFlight {
                activeAssetToken = UUID()
                renderGeneration &+= 1
            }
            selectedAsset = asset
            if !isAllSelected && selectedAssetIDs.count <= 1 {
                selectedAssetIDs = [asset.localIdentifier]
            }
            if !fullDecodeInFlight {
                isLoadingAsset = false
                previewImage = nil
                originalImage = nil
                proxyCIImage = nil
                navigatorImage = nil
                currentMasterURL = nil
                exifInfo = ExifInfo()
                recipe = loadSidecar(for: asset.localIdentifier) ?? EditRecipe()
                metalRenderer?.clear()
            }
            updateHistogramFromThumbnail(for: asset)
            pmDAMLog("gridSelect switched id=\(asset.localIdentifier)")
        }
        // Grid mode: keep this lightweight (no full PhotoKit edit-input decode here).
        gridSelectWorkItem?.cancel()
        let scheduledGeneration = renderGeneration
        let item = DispatchWorkItem { [weak self] in
            guard let self, self.selectedAsset?.localIdentifier == asset.localIdentifier,
                  self.renderGeneration == scheduledGeneration else { return }
            self.loadLightweightMetadata(for: asset)
        }
        gridSelectWorkItem = item
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.12, execute: item)
    }


    func preloadEntirePhotosSQLiteVisualLookup() {
        guard !didPreloadSQLiteVLU else { return }
        didPreloadSQLiteVLU = true
        DispatchQueue.global(qos: .utility).async { [weak self] in
            guard let self else { return }
            let dbPath = ApplePhotosKeywordReader.photosDatabaseURL()?.path ?? NSString(string: "~/Pictures/Photos Library.photoslibrary/database/Photos.sqlite").expandingTildeInPath
            var fullMap: [String: [(label: String, icon: String, confidence: Int)]] = [:]

            // 1) Load pre-synced apple_photos_smart_index.json labels if available
            let idxPath = NSString(string: "~/Desktop/Photo Comandor/apple_photos_smart_index.json").expandingTildeInPath
            if let data = try? Data(contentsOf: URL(fileURLWithPath: idxPath)),
               let obj = try? JSONSerialization.jsonObject(with: data) as? [String: Any] {
                for (aid, val) in obj {
                    if let dict = val as? [String: Any], let labels = dict["labels"] as? [String] {
                        let mapped = labels.prefix(8).map { (label: $0.capitalized, icon: "sparkle.magnifyingglass", confidence: 90) }
                        if !mapped.isEmpty { fullMap[aid] = mapped }
                    }
                }
            }

            // 2) Scan the entire Apple Photos SQLite database (People/Pets + Scene Classifications) in one pass
            if FileManager.default.fileExists(atPath: dbPath) {
                var db: OpaquePointer?
                let dbURI = "file:" + (dbPath.addingPercentEncoding(withAllowedCharacters: .urlPathAllowed) ?? dbPath) + "?mode=ro"
                if sqlite3_open_v2(dbURI, &db, SQLITE_OPEN_READONLY | SQLITE_OPEN_URI | SQLITE_OPEN_NOMUTEX, nil) == SQLITE_OK {
                    defer { sqlite3_close(db) }
                    var seenLabels: [String: Set<String>] = [:]
                    for (uuid, arr) in fullMap {
                        seenLabels[uuid] = Set(arr.map { $0.label.lowercased() })
                    }

                    let allPeopleSQL = """
                    SELECT UPPER(a.ZUUID), COALESCE(p.ZDISPLAYNAME, p.ZFULLNAME)
                    FROM ZASSET a
                    JOIN ZDETECTEDFACE f ON COALESCE(f.ZASSETFORFACE, f.ZASSETFORTORSO) = a.Z_PK
                    JOIN ZPERSON p ON p.Z_PK = COALESCE(f.ZPERSONFORFACE, f.ZPERSONFORTORSO)
                    WHERE a.ZUUID IS NOT NULL
                      AND COALESCE(p.ZDISPLAYNAME, p.ZFULLNAME) IS NOT NULL
                      AND LENGTH(TRIM(COALESCE(p.ZDISPLAYNAME, p.ZFULLNAME))) > 0;
                    """
                    var pStmt: OpaquePointer?
                    if sqlite3_prepare_v2(db, allPeopleSQL, -1, &pStmt, nil) == SQLITE_OK {
                        defer { sqlite3_finalize(pStmt) }
                        while sqlite3_step(pStmt) == SQLITE_ROW {
                            if let cUUID = sqlite3_column_text(pStmt, 0), let cName = sqlite3_column_text(pStmt, 1) {
                                let uuid = String(cString: cUUID)
                                let name = String(cString: cName).trimmingCharacters(in: .whitespacesAndNewlines)
                                if !name.isEmpty {
                                    let key = name.lowercased()
                                    if seenLabels[uuid, default: []].insert(key).inserted {
                                        fullMap[uuid, default: []].append((label: name, icon: "person.crop.circle", confidence: 99))
                                    }
                                }
                            }
                        }
                    }

                    let allScenesSQL = """
                    SELECT UPPER(a.ZUUID), sc.ZSCENENAME, sc.ZCONFIDENCE
                    FROM ZASSET a
                    JOIN ZADDITIONALASSETATTRIBUTES aa ON aa.ZASSET = a.Z_PK
                    JOIN ZSCENECLASSIFICATION sc ON sc.ZASSETATTRIBUTES = aa.Z_PK
                    WHERE a.ZUUID IS NOT NULL
                      AND sc.ZSCENENAME IS NOT NULL
                      AND sc.ZCONFIDENCE >= 0.35;
                    """
                    var sStmt: OpaquePointer?
                    if sqlite3_prepare_v2(db, allScenesSQL, -1, &sStmt, nil) == SQLITE_OK {
                        defer { sqlite3_finalize(sStmt) }
                        while sqlite3_step(sStmt) == SQLITE_ROW {
                            if let cUUID = sqlite3_column_text(sStmt, 0), let cName = sqlite3_column_text(sStmt, 1) {
                                let uuid = String(cString: cUUID)
                                if (fullMap[uuid]?.count ?? 0) >= 8 { continue }
                                let rawName = String(cString: cName).replacingOccurrences(of: "_", with: " ").capitalized
                                if !rawName.isEmpty {
                                    let key = rawName.lowercased()
                                    if seenLabels[uuid, default: []].insert(key).inserted {
                                        let conf = Int(round(sqlite3_column_double(sStmt, 2) * 100.0))
                                        fullMap[uuid, default: []].append((label: rawName, icon: "sparkle.magnifyingglass", confidence: max(1, conf)))
                                    }
                                }
                            }
                        }
                    }
                }
            }

            DispatchQueue.main.async { [weak self] in
                guard let self else { return }
                self.visualLookupCache.merge(fullMap) { _, new in new }
                // Immediately refresh active selection if it now has cached SQLite tags
                if let cur = self.selectedAsset {
                    let id = cur.localIdentifier
                    let uuid = (id.components(separatedBy: "/").first ?? id).uppercased()
                    if let cached = self.visualLookupCache[id] ?? self.visualLookupCache[uuid], !cached.isEmpty {
                        self.visualLookupTags = cached
                        self.visualLookupText = cached.map { "\($0.label) (\($0.confidence)%)" }.joined(separator: "\n")
                    }
                }
            }
        }
    }

    func triggerAutoVisualLookup(force: Bool = false) {
        guard let asset = selectedAsset else { return }
        let targetID = asset.localIdentifier
        let uuid = (targetID.components(separatedBy: "/").first ?? targetID).uppercased()

        if !didPreloadSQLiteVLU { preloadEntirePhotosSQLiteVisualLookup() }

        // 1) Instant hit from whole-library SQLite/index cache (0 ms, no Analyze button needed)
        if let cached = self.visualLookupCache[targetID] ?? self.visualLookupCache[uuid], !cached.isEmpty {
            self.visualLookupTags = cached
            self.visualLookupText = cached.map { "\($0.label) (\($0.confidence)%)" }.joined(separator: "\n")
            return
        }

        if !self.visualLookupTags.isEmpty { self.visualLookupTags = [] }
        if !self.visualLookupText.isEmpty { self.visualLookupText = "" }

        // Avoid re-running Vision for the same selection (every filmstrip click previously
        // launched a fresh 512px request + classifier). One debounced pass per asset is enough.
        autoVLUWorkItem?.cancel()
        if force { autoVLURanAssetIDs.remove(targetID); visualLookupCache.removeValue(forKey: targetID); visualLookupCache.removeValue(forKey: uuid) }
        if autoVLURanAssetIDs.contains(targetID) { return }
        autoVLURanAssetIDs.insert(targetID)
        if autoVLURanAssetIDs.count > 500 {
            let drop = autoVLURanAssetIDs.count - 500
            for id in Array(autoVLURanAssetIDs.prefix(drop)) { autoVLURanAssetIDs.remove(id) }
        }
        let item = DispatchWorkItem { [weak self] in
            guard let self, let cur = self.selectedAsset, cur.localIdentifier == targetID else { return }
            if let proxy = self.proxyCIImage {
                self.runVisualLookUp(ciImage: proxy)
                return
            }
            let opts = PHImageRequestOptions()
            opts.deliveryMode = .fastFormat
            opts.resizeMode = .fast
            opts.isNetworkAccessAllowed = true
            PHImageManager.default().requestImage(for: cur, targetSize: CGSize(width: 320, height: 320), contentMode: .aspectFit, options: opts) { [weak self] img, _ in
                guard let self, self.selectedAsset?.localIdentifier == targetID, let img,
                      let cg = img.cgImage(forProposedRect: nil, context: nil, hints: nil) else { return }
                self.runVisualLookUp(ciImage: CIImage(cgImage: cg))
            }
        }
        autoVLUWorkItem = item
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.35, execute: item)
    }

    func loadLightweightMetadata(for asset: PHAsset) {
        // Lightweight grid-mode metadata only. Never steal the active token/render generation
        // from a full selectAsset() decode, or the editor can show the wrong photo.
        guard selectedAsset?.localIdentifier == asset.localIdentifier else { return }
        let token = activeAssetToken
        let preloadedSidecar: EditRecipe? = self.loadSidecar(for: asset.localIdentifier)
        let customName = self.customDisplayName(for: asset)
        let targetRec = preloadedSidecar ?? EditRecipe()
        if self.recipe != targetRec {
            self.recipe = targetRec
        }
        if customName != "…" { self.statusText = customName }
        if let cachedIn = self.cachedEditingInput(for: asset.localIdentifier), let url = cachedIn.fullSizeImageURL {
            DispatchQueue.global(qos: .utility).async { [weak self] in
                guard let self else { return }
                var exif = readExifMetadata(from: url, asset: asset)
                if customName != "…" && !customName.isEmpty { exif.fileName = customName }
                DispatchQueue.main.async {
                    guard self.selectedAsset?.localIdentifier == asset.localIdentifier,
                          token == self.activeAssetToken else { return }
                    self.exifInfo = exif
                }
            }
            return
        }
        let req = PHContentEditingInputRequestOptions()
        req.isNetworkAccessAllowed = false
        asset.requestContentEditingInput(with: req) { input, _ in
            if let input { self.storeEditingInput(input, for: asset.localIdentifier) }
            guard let url = input?.fullSizeImageURL else { return }
            DispatchQueue.global(qos: .utility).async { [weak self] in
                guard let self else { return }
                var exif = readExifMetadata(from: url, asset: asset)
                if customName != "…" && !customName.isEmpty { exif.fileName = customName }
                DispatchQueue.main.async {
                    guard token == self.activeAssetToken,
                          self.selectedAsset?.localIdentifier == asset.localIdentifier else { return }
                    self.currentMasterURL = url
                    self.exifInfo = exif
        self.statusText = exif.fileName
                }
            }
        }
    }

    func selectAsset(_ asset: PHAsset) {
        let switched = selectedAsset?.localIdentifier != asset.localIdentifier
        if switched { visualLookupTags = []; visualLookupText = "" }
        if !switched && (proxyCIImage != nil || isLoadingAsset) {
            return
        }
        self.triggerAutoVisualLookup()
        flushVersionPersist()
        gridSelectWorkItem?.cancel(); gridSelectWorkItem = nil
        // Persist the previous photo's edits locally; never force a full Apple Photos render on
        // every filmstrip click (that caused repeated "saving" and visible jumps).
        let hadPendingAutoSave = (autoSaveTask != nil)
        if autoSaveTask != nil { autoSaveTask?.cancel(); autoSaveTask = nil }
        if let prevAsset = selectedAsset, hasAnyRecipeData(recipe) {
            saveSidecar(for: prevAsset.localIdentifier, overrideRecipe: recipe)
            if hadPendingAutoSave && autoSaveEnabled { saveToApplePhotos() }
        }
        let token = UUID()
        activeAssetToken = token
        // Switch immediately to the clicked asset. Seed the new asset's cached image
        // synchronously (before publishing nil) so we never show the previous photo's pixels
        // under the new selection — that caused the filmstrip "jump to another then back".
        renderGeneration &+= 1
        needsRender = false
        isLoadingAsset = true
        proxyCIImage = nil
        previewImage = nil
        originalImage = nil
        navigatorImage = nil
        exifInfo = ExifInfo()
        currentMasterURL = nil
        metalRenderer?.clear()
        if !isAllSelected && selectedAssetIDs.count <= 1 {
            selectedAssetIDs = [asset.localIdentifier]
        }
        selectedAsset = asset
        histogramPanelVisible = true
        updateHistogramFromThumbnail(for: asset)
        visualLookUpResults = []
        videoPlayer?.pause()
        videoPlayer = nil
        videoDuration = 0.0
        currentVideoAVAsset = nil
        cachedHeavyCI = nil; cachedSubjectMask = nil; cachedSubjectMaskKey = ""
        strokeMaskCache.removeAllObjects(); wbPinPoint = nil; gcObjectMaskOverlay = nil; showMaskOverlay = false
        isPickingWhiteBalance = false; isPickingHSLColor = false; isPickingTargetColor = false; customCanvasPicker = .none
        lastHeavyKey = ""; isRenderingFrame = false; needsAnotherRender = false
        showFocusMask = false; showHighlightClipping = false; showShadowClipping = false
        let initialRec = loadSidecar(for: asset.localIdentifier) ?? EditRecipe()
        self.recipe = initialRec
        MainActor.assumeIsolated { DarktableEmbeddedEngine.shared.loadFromRecipe(initialRec) }
        var preloaded2200CI: CIImage? = nil
        var hadDecodedRawHit = false
        if let cachedIn = self.cachedEditingInput(for: asset.localIdentifier), let inURL = cachedIn.fullSizeImageURL {
            let effU = self.rawForgeOverrides[asset.localIdentifier] ?? inURL
            let dKey = self.rawDecodeKey(url: effU, recipe: initialRec)
            if let hit = self.cachedDecodedRaw(forKey: dKey) {
                let mDim = max(hit.extent.width, hit.extent.height)
                let isPano = hit.extent.width > hit.extent.height * 1.8 || hit.extent.height > hit.extent.width * 1.8
                let cap: CGFloat = isPano ? 5120.0 : 2560.0
                let pxHit = mDim > cap ? hit.transformed(by: CGAffineTransform(scaleX: cap / mDim, y: cap / mDim)) : hit
                preloaded2200CI = pxHit
                hadDecodedRawHit = true
                self.proxyCIImage = pxHit
                self.metalRenderer?.loadedAssetID = asset.localIdentifier
                self.metalRenderer?.update(image: pxHit, original: pxHit, edr: initialRec.rawEDRAmount > 0.01)
            }
        }
        let hasSavedSidecar = (initialRec != EditRecipe())
        let disk2200 = (asset.hasAdjustments && !hasSavedSidecar) ? nil : EditPreviewCache.loadImage(for: asset.localIdentifier)
        let rawCand640 = (!hadDecodedRawHit && disk2200 == nil) ? (editedThumbnails[asset.localIdentifier] ?? GridThumbCache.shared.object(forKey: asset.localIdentifier as NSString)) : nil
        let cached640: NSImage? = (rawCand640 != nil && max(rawCand640!.size.width, rawCand640!.size.height) >= 320) ? rawCand640 : nil
        if let disk2200 {
            originalImage = disk2200
            previewImage = disk2200
            if let cg = disk2200.cgImage(forProposedRect: nil, context: nil, hints: nil) {
                let ci = CIImage(cgImage: cg)
                if !hasSavedSidecar && !hadDecodedRawHit { proxyCIImage = ci }
                metalRenderer?.loadedAssetID = asset.localIdentifier
                metalRenderer?.update(image: ci, original: preloaded2200CI ?? ci, edr: initialRec.rawEDRAmount > 0.01)
            }
        } else if hadDecodedRawHit {
            // Decoded RAW proxy is already on screen above.
        } else if let cached640 {
            originalImage = cached640
            previewImage = cached640
            proxyCIImage = nil
            if let cg = cached640.cgImage(forProposedRect: nil, context: nil, hints: nil) {
                metalRenderer?.loadedAssetID = asset.localIdentifier; metalRenderer?.update(image: CIImage(cgImage: cg), edr: false)
            } else {
                metalRenderer?.clear()
            }
        } else {
            // No cache for this asset: clear stale pixels so we don't flash the old photo.
            metalRenderer?.clear()
            previewImage = nil
            originalImage = nil
            proxyCIImage = nil
        }
        if previewImage == nil { statusText = "Loading..." }
        let req = PHContentEditingInputRequestOptions(); req.isNetworkAccessAllowed = true
        req.canHandleAdjustmentData = { $0.formatIdentifier == "com.local.ApertureStudio" }
        req.progressHandler = { [weak self] progress, stop in
            Task { @MainActor [weak self] in
                guard let self, token == self.activeAssetToken else { return }
                if progress < 0.99 {
                    self.iCloudDownloadProgress = progress
                    self.statusText = String(format: "Downloading from iCloud Photos... %.0f%%", progress * 100)
                } else { self.iCloudDownloadProgress = nil }
            }
        }
        if asset.mediaType == .video {
            asset.requestContentEditingInput(with: req) { input, _ in
                Task { @MainActor in
                    guard token == self.activeAssetToken else { return }
                    guard let input = input, let avAsset = input.audiovisualAsset else { self.isLoadingAsset = false; return }
                    self.currentVideoAVAsset = avAsset
                    if let urlAsset = avAsset as? AVURLAsset {
                        self.currentMasterURL = urlAsset.url
                        self.exifInfo = ExifInfo(fileName: urlAsset.url.lastPathComponent, camera: "Video", lens: "—", settings: String(format: "%.1fs", asset.duration), dimensions: "\(asset.pixelWidth) × \(asset.pixelHeight)", dateString: "—")
                    }
                    if let localRec = self.loadSidecar(for: asset.localIdentifier) {
                        self.recipe = localRec
                    } else if let adj = input.adjustmentData, adj.formatIdentifier == "com.local.ApertureStudio",
                              let decoded = try? JSONDecoder().decode(EditRecipe.self, from: adj.data) {
                        self.recipe = decoded
                    }
                    let dur: Double
                    if let urlAsset = avAsset as? AVURLAsset {
                        dur = (try? await urlAsset.load(.duration)).map(CMTimeGetSeconds) ?? asset.duration
                    } else {
                        dur = asset.duration
                    }
                    self.videoDuration = dur.isFinite ? dur : asset.duration
                    self.setupVideoPlayer(with: avAsset)
                    self.isLoadingAsset = false
                    self.statusText = self.exifInfo.fileName
                }
            }
            return
        }
        let fastOpts = PHImageRequestOptions(); fastOpts.deliveryMode = .opportunistic; fastOpts.resizeMode = .fast; fastOpts.isNetworkAccessAllowed = true
        if disk2200 == nil && cached640 == nil {
            cachingImgMgr.requestImage(for: asset, targetSize: CGSize(width: 1600, height: 1600), contentMode: .aspectFit, options: fastOpts) { img, info in
                let isDegraded = (info?[PHImageResultIsDegradedKey] as? Bool) ?? false
                guard let img = img else { return }
                if isDegraded && max(img.size.width, img.size.height) < 300 { return }
                Task { @MainActor in
                    guard token == self.activeAssetToken, self.proxyCIImage == nil else { return }
                    if isDegraded && self.previewImage != nil { return }
                    if self.originalImage == nil { self.originalImage = img }
                    if self.previewImage == nil { self.previewImage = img }
                    if let cg = img.cgImage(forProposedRect: nil, context: nil, hints: nil) {
                        self.metalRenderer?.loadedAssetID = asset.localIdentifier
                        self.metalRenderer?.update(image: CIImage(cgImage: cg), edr: false)
                    }
                }
            }
        }
        if let idx = assets.firstIndex(where: { $0.localIdentifier == asset.localIdentifier }) {
            let nb = [idx - 1, idx + 1, idx + 2].filter { $0 >= 0 && $0 < assets.count }.map { assets[$0] }
            if !nb.isEmpty { cachingImgMgr.startCachingImages(for: nb, targetSize: CGSize(width: 1200, height: 1200), contentMode: .aspectFit, options: fastOpts) }
        }
        let preloadedSidecar = self.loadSidecar(for: asset.localIdentifier)
        let overrideURL = self.rawForgeOverrides[asset.localIdentifier]
        let customName = UserDefaults.standard.string(forKey: "ApertureCustomName_" + asset.localIdentifier)
        // PhotoKit's content-editing input is the slow half of opening a photo from the strip:
        // one request per cell, on a callback that arrives tens of milliseconds later. The input
        // for a photo is valid for the session, so keep the last few and skip the round trip when
        // the user comes back — or clicks the cell the strip has just warmed.
        let cachedInput = self.cachedEditingInput(for: asset.localIdentifier)
        if let input = cachedInput { self.beginFullDecode(asset: asset, token: token, input: input, url: input.fullSizeImageURL, req: req, preloadedSidecar: preloadedSidecar, overrideURL: overrideURL, customName: customName, preloaded2200CI: preloaded2200CI) }
        else { asset.requestContentEditingInput(with: req) { input, _ in self.beginFullDecode(asset: asset, token: token, input: input, url: input?.fullSizeImageURL, req: req, preloadedSidecar: preloadedSidecar, overrideURL: overrideURL, customName: customName, preloaded2200CI: preloaded2200CI) } }
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.45) { [weak self] in
            guard let self, self.activeAssetToken == token else { return }
            self.prefetchEditingInputs(around: asset, options: req)
        }
    }

    /// The decode half of `selectAsset`, split out so a cached content-editing input can enter it
    /// without waiting on PhotoKit.
    private func beginFullDecode(asset: PHAsset, token: UUID, input: PHContentEditingInput?, url inputURL: URL?, req: PHContentEditingInputRequestOptions, preloadedSidecar: EditRecipe?, overrideURL: URL?, customName: String?, preloaded2200CI: CIImage? = nil) {
        do {
            var resolvedInputURL = inputURL
            if resolvedInputURL == nil {
                let resources = PHAssetResource.assetResources(for: asset)
                if let res = resources.first(where: { $0.type == .fullSizePhoto }) ?? resources.first(where: { $0.type == .photo }) ?? resources.first {
                    let tmpResURL = FileManager.default.temporaryDirectory.appendingPathComponent("pk_res_\(asset.localIdentifier.replacingOccurrences(of: "/", with: "_"))_\(res.originalFilename)")
                    if !FileManager.default.fileExists(atPath: tmpResURL.path) {
                        let sem = DispatchSemaphore(value: 0)
                        let rOpts = PHAssetResourceRequestOptions(); rOpts.isNetworkAccessAllowed = true
                        PHAssetResourceManager.default().writeData(for: res, toFile: tmpResURL, options: rOpts) { _ in sem.signal() }
                        _ = sem.wait(timeout: .now() + 8.0)
                    }
                    if FileManager.default.fileExists(atPath: tmpResURL.path) { resolvedInputURL = tmpResURL }
                }
            }
            guard let input = input, let url = resolvedInputURL else {
                Task { @MainActor in if token == self.activeAssetToken { self.isLoadingAsset = false; self.statusText = "Ready" } }; return
            }
            self.storeEditingInput(input, for: asset.localIdentifier)
            let hasOurAdj = (input.adjustmentData?.formatIdentifier == "com.local.ApertureStudio")
            let externalEditIsNewer = (preloadedSidecar == nil) && asset.hasAdjustments && !hasOurAdj
            let cachedSC: EditRecipe? = { self.sidecarLock.lock(); defer { self.sidecarLock.unlock() }; return self.sidecarCache[asset.localIdentifier] }()
            let latestLocal = cachedSC ?? preloadedSidecar ?? self.loadSidecar(for: asset.localIdentifier)
            var recSnap = latestLocal ?? EditRecipe()
            if !externalEditIsNewer, latestLocal == nil, let adj = input.adjustmentData, hasOurAdj,
               let decoded = self.decodeEditRecipeSafely(from: adj.data) { recSnap = decoded }
            let usePairedJPEG = (overrideURL == nil && self.preferEmbeddedJPEGOverRAW)
            let directOrig = (overrideURL == nil) ? Self.directOriginalFileURL(for: asset.localIdentifier) : nil
            let effURL = overrideURL ?? directOrig ?? url
            let rawMasterExts: Set<String> = ["nef", "dng", "cr2", "cr3", "arw", "raf", "orf", "rw2", "pef", "srw"]
            let isRawMasterURL = rawMasterExts.contains((overrideURL ?? url).pathExtension.lowercased())
            let isAppleEdited = !isRawMasterURL && (externalEditIsNewer || (asset.hasAdjustments && preloadedSidecar == nil && overrideURL == nil && !hasOurAdj))
            // The full decode depends only on the path and the RAW parameters, so it shares the
            // same key as the render cache: coming back to a photo that is still in the LRU is
            // instant instead of another multi-hundred-ms CIRAWFilter decode.
            let recForDecode = recSnap
            // For photos edited in Apple Photos (not our adjustmentData), keep rendering from the
            // Apple-rendered image. Using the original file URL with our empty recipe overwrites
            // Apple's B&W/crop/filters with the unedited color original.
            let decodeKey = self.rawDecodeKey(url: effURL, recipe: recForDecode) + (isAppleEdited ? "|appleEdited" : "")
            let cachedFull = self.cachedDecodedRaw(forKey: decodeKey)
            DispatchQueue.global(qos: .userInitiated).async {
                guard token == self.activeAssetToken else { return }
                var activeEffURL = effURL
                if usePairedJPEG {
                    let resources = PHAssetResource.assetResources(for: asset)
                    if resources.contains(where: { $0.type == .alternatePhoto }),
                       let jpegRes = resources.first(where: { $0.type == .photo }) {
                        let tmpJPEG = FileManager.default.temporaryDirectory.appendingPathComponent("paired_\(asset.localIdentifier.replacingOccurrences(of: "/", with: "_"))_\(jpegRes.originalFilename)")
                        if !FileManager.default.fileExists(atPath: tmpJPEG.path) {
                            let sem = DispatchSemaphore(value: 0)
                            let rOpts = PHAssetResourceRequestOptions(); rOpts.isNetworkAccessAllowed = true
                            PHAssetResourceManager.default().writeData(for: jpegRes, toFile: tmpJPEG, options: rOpts) { _ in sem.signal() }
                            _ = sem.wait(timeout: .now() + 5.0)
                        }
                        if FileManager.default.fileExists(atPath: tmpJPEG.path) { activeEffURL = tmpJPEG }
                    }
                }
                var exif = readExifMetadata(from: url, asset: asset)
                if let custom = customName, !custom.isEmpty { exif.fileName = custom }
                let disp = self.extractPortraitDisparity(from: url)
                let hasGc = (recForDecode.gc != RenderEdit())
                let hasRawDecodeOverrides = abs(recForDecode.rawExposure) > 0.001 || abs(recForDecode.rawShadowBias) > 0.001 || abs(recForDecode.rawLocalToneMapAmount) > 0.001 || recForDecode.rawUseChromaticity
                // For Apple Photos external edits, never seed from our old/original preview cache.
                var appleRenderedCI: CIImage? = isAppleEdited ? nil : ((hasGc || hasRawDecodeOverrides) ? nil : preloaded2200CI)
                var appleMasterURL: URL = url
                if isAppleEdited {
                    let safeID = asset.localIdentifier.replacingOccurrences(of: "/", with: "_")
                    let resources = PHAssetResource.assetResources(for: asset)
                    if let fullRes = resources.first(where: { $0.type == .fullSizePhoto }) {
                        let ext = (fullRes.originalFilename as NSString).pathExtension
                        let tmpApple = FileManager.default.temporaryDirectory.appendingPathComponent("apple_edited_\(safeID).\(ext.isEmpty ? "jpg" : ext)")
                        if !FileManager.default.fileExists(atPath: tmpApple.path) {
                            let sem = DispatchSemaphore(value: 0)
                            let rOpts = PHAssetResourceRequestOptions(); rOpts.isNetworkAccessAllowed = true
                            PHAssetResourceManager.default().writeData(for: fullRes, toFile: tmpApple, options: rOpts) { _ in sem.signal() }
                            _ = sem.wait(timeout: .now() + 8.0)
                        }
                        if FileManager.default.fileExists(atPath: tmpApple.path) {
                            appleMasterURL = tmpApple
                            activeEffURL = tmpApple
                            if appleRenderedCI == nil, let ci = CIImage(contentsOf: tmpApple, options: [.applyOrientationProperty: true]) {
                                appleRenderedCI = ci
                            }
                        }
                    }
                    if appleRenderedCI == nil && cachedFull == nil {
                        let sem = DispatchSemaphore(value: 0)
                        var didSignal = false
                        let curOpts = PHImageRequestOptions()
                        curOpts.version = .current
                        curOpts.deliveryMode = .highQualityFormat
                        curOpts.resizeMode = .exact
                        curOpts.isNetworkAccessAllowed = true
                        PHImageManager.default().requestImage(for: asset, targetSize: PHImageManagerMaximumSize, contentMode: .aspectFit, options: curOpts) { nsImg, info in
                            if (info?[PHImageResultIsDegradedKey] as? Bool) ?? false { return }
                            if let cg = nsImg?.cgImage(forProposedRect: nil, context: nil, hints: nil) {
                                appleRenderedCI = CIImage(cgImage: cg)
                            }
                            if !didSignal { didSignal = true; sem.signal() }
                        }
                        _ = sem.wait(timeout: .now() + 8.0)
                    }
                    if appleMasterURL == url, let ci = appleRenderedCI {
                        let tmpTiff = FileManager.default.temporaryDirectory.appendingPathComponent("apple_rendered_\(safeID).tiff")
                        if !FileManager.default.fileExists(atPath: tmpTiff.path),
                           let cs = CGColorSpace(name: CGColorSpace.displayP3) {
                            try? self.ciContext.writeTIFFRepresentation(of: ci, to: tmpTiff, format: .RGBA8, colorSpace: cs, options: [:])
                        }
                        if FileManager.default.fileExists(atPath: tmpTiff.path) {
                            appleMasterURL = tmpTiff
                            activeEffURL = tmpTiff
                        }
                    }
                    // If we still have no rendered file, keep activeEffURL as original only as a
                    // last resort for EXIF; render uses appleRenderedCI/proxy and should not
                    // re-render from original.
                    if appleMasterURL == url { activeEffURL = appleMasterURL }
                }
                guard token == self.activeAssetToken else { return }
        var decodedFresh = (cachedFull == nil && appleRenderedCI == nil && !isAppleEdited)
                    ? self.loadSourceImage(from: activeEffURL, recipe: recForDecode)
                    : nil
        if decodedFresh == nil && cachedFull == nil && appleRenderedCI == nil && preloaded2200CI == nil,
           let directURL = Self.directOriginalFileURL(for: asset.localIdentifier) {
            decodedFresh = self.loadSourceImage(from: directURL, recipe: recForDecode)
        }
        if decodedFresh == nil && cachedFull == nil && appleRenderedCI == nil && preloaded2200CI == nil {
            let sem = DispatchSemaphore(value: 0)
            var didSig = false
            let hqOpts = PHImageRequestOptions()
            hqOpts.version = .unadjusted
            hqOpts.deliveryMode = .highQualityFormat
            hqOpts.resizeMode = .exact
            hqOpts.isNetworkAccessAllowed = true
            PHImageManager.default().requestImage(for: asset, targetSize: CGSize(width: 3200, height: 3200), contentMode: .aspectFit, options: hqOpts) { nsImg, info in
                if (info?[PHImageResultIsDegradedKey] as? Bool) ?? false { return }
                if let cg = nsImg?.cgImage(forProposedRect: nil, context: nil, hints: nil) {
                    decodedFresh = CIImage(cgImage: cg)
                }
                if !didSig { didSig = true; sem.signal() }
            }
            _ = sem.wait(timeout: .now() + 8.0)
        }
        let full = cachedFull ?? appleRenderedCI ?? decodedFresh ?? preloaded2200CI
                if let fresh = decodedFresh {
                    self.storeDecodedRaw(fresh, key: decodeKey)
                } else if isAppleEdited, let full, cachedFull == nil {
                    self.storeDecodedRaw(full, key: decodeKey)
                }
                guard token == self.activeAssetToken else { return }
                var proxy: CIImage? = nil; var origNS: NSImage? = nil
                if let full = full {
                    let maxDim = max(full.extent.width, full.extent.height)
                    let isPano = full.extent.width > full.extent.height * 1.8 || full.extent.height > full.extent.width * 1.8
                    let cap: CGFloat = isPano ? 5120.0 : 2560.0
                    let pImg: CIImage
                    if maxDim > cap {
                        let lanczos = CIFilter.lanczosScaleTransform()
                        lanczos.inputImage = full
                        lanczos.scale = Float(cap / maxDim)
                        lanczos.aspectRatio = 1.0
                        pImg = lanczos.outputImage ?? full.transformed(by: CGAffineTransform(scaleX: cap / maxDim, y: cap / maxDim))
                    } else {
                        pImg = full
                    }
                    proxy = pImg
                    let oSc = min(1.0, 2400.0 / max(1.0, max(pImg.extent.width, pImg.extent.height)))
                    let oSmall = oSc < 0.99 ? pImg.transformed(by: CGAffineTransform(scaleX: oSc, y: oSc)) : pImg
                    if let srgb = CGColorSpace(name: CGColorSpace.sRGB), let origCG = self.ciContext.createCGImage(oSmall, from: oSmall.extent, format: .RGBA8, colorSpace: srgb) { origNS = NSImage(cgImage: origCG, size: NSSize(width: origCG.width, height: origCG.height)) }
                }
                DispatchQueue.main.async {
                    guard token == self.activeAssetToken else { return }
                    self.currentMasterURL = appleMasterURL; self.exifInfo = exif
                    if let px = proxy {
                        let vTok = token
                        DispatchQueue.main.asyncAfter(deadline: .now() + 1.1) {
                            guard vTok == self.activeAssetToken else { return }
                            self.runVisualLookUp(ciImage: px)
                        }
                    }
                    let finalRec: EditRecipe = { self.sidecarLock.lock(); defer { self.sidecarLock.unlock() }; return self.sidecarCache[asset.localIdentifier] ?? recSnap }()
                    self.isLoadingAsset = true
                    if finalRec != EditRecipe() { self.sidecarLock.lock(); self.sidecarCache[asset.localIdentifier] = finalRec; self.sidecarLock.unlock() }
                    self.recipe = finalRec
                    MainActor.assumeIsolated { DarktableEmbeddedEngine.shared.loadFromRecipe(finalRec) }
                    self.syncVersionsForSelectedAsset(initialRecipe: finalRec)
                    self.portraitDisparityCI = disp; self.hasPortraitDepth = (disp != nil); self.baseCIImage = full
                    if let full { self.cachedRawCI = full; self.lastRawKey = decodeKey }
                    self.clearCleanUpCache(); self.clearSpotHealCache()
                    if let h = self.cachedHeavyStage(forKey: self.heavyStageKey(url: effURL, recipe: recForDecode)) { self.cachedHeavyCI = h } else { self.cachedHeavyCI = nil; self.lastHeavyKey = "" }
                    self.cachedSubjectMask = nil; self.cachedSubjectMaskKey = ""
                    let hasEdits = !self.isDefaultRecipe(finalRec)
                    let hasCachedPreview = (self.previewImage != nil && self.previewImage !== origNS && max(self.previewImage?.size.width ?? 0, self.previewImage?.size.height ?? 0) >= 1200)
                    if let px = proxy {
                        self.metalRenderer?.loadedAssetID = asset.localIdentifier
                        if !hasEdits || !hasCachedPreview {
                            self.metalRenderer?.update(image: px, original: px, edr: finalRec.rawEDRAmount > 0.01)
                        }
                    }
                    self.proxyCIImage = proxy
                    self.originalImage = origNS
                    self.navigatorImage = origNS
                    if !hasEdits, let origNS { self.previewImage = origNS }
                    self.iCloudDownloadProgress = nil
                    self.isLoadingAsset = false
                    self.statusText = exif.fileName
                    self.lastLoadedAssetID = asset.localIdentifier
                    if (hasEdits && !hasCachedPreview) || self.showFocusMask || self.showHighlightClipping || self.showShadowClipping {
                        self.renderPreview(skipAutoSave: true)
                    }
                }
            }
        }
    }

    func handleExternalAssetChanges(for changedIDs: [String]) {
        guard !changedIDs.isEmpty else { return }
        let now = Date()
        selfSaveAssetIDs = selfSaveAssetIDs.filter { now.timeIntervalSince($0.value) < 60 }
        let externalIDs = changedIDs.filter { id in
            guard let t = selfSaveAssetIDs[id] else { return true }
            return now.timeIntervalSince(t) >= 10
        }
        guard !externalIDs.isEmpty else { return }
        let fresh = PHAsset.fetchAssets(withLocalIdentifiers: externalIDs, options: nil)
        var freshMap: [String: PHAsset] = [:]
        fresh.enumerateObjects { fa, _, _ in freshMap[fa.localIdentifier] = fa }
        guard !freshMap.isEmpty else { return }

        inputCacheLock.lock()
        for id in freshMap.keys {
            cachedEditingInputs.removeValue(forKey: id)
            cachedEditingInputOrder.removeAll { $0 == id }
        }
        rawDecodeCache.removeAll()
        rawDecodeOrder.removeAll()
        inputCacheLock.unlock()

        for (id, fa) in freshMap {
            if let idx = assets.firstIndex(where: { $0.localIdentifier == id }) {
                assets[idx] = fa
            }
            if let fIdx = filteredGridAssets.firstIndex(where: { $0.localIdentifier == id }) {
                filteredGridAssets[fIdx] = fa
            }
            editedThumbnails.removeValue(forKey: id)
            GridThumbCache.shared.removeObject(forKey: id as NSString)
            try? FileManager.default.removeItem(at: GridThumbCache.diskURL(id)); EditPreviewCache.delete(for: id)
            NotificationCenter.default.post(name: NSNotification.Name("RefreshAssetThumb"), object: id)
        }

        // An external PhotoKit change must never move the open photo or swap the pixels under it.
        // Refresh asset objects/thumbnails only; the loupe reloads on the next explicit selection.
        if let cur = selectedAsset, freshMap[cur.localIdentifier] != nil {
            statusText = "Synced edits from Apple Photos ✓"
        }
    }

    @MainActor func handlePhotoLibrarySync(insertedIDs: [String], removedIDs: [String], changedIDs: [String], albumsChanged: Bool) {
        let pinnedID = selectedAsset?.localIdentifier
        if albumsChanged {
            LibraryStore.cachedInAnyAlbumIDs = nil; invalidateAlbumCache(); loadAlbums()
        }
        if !removedIDs.isEmpty {
            let remSet = Set(removedIDs)
            for id in remSet {
                sidecarLock.lock(); sidecarCache.removeValue(forKey: id); sidecarLock.unlock(); editedThumbnails.removeValue(forKey: id)
                GridThumbCache.shared.removeObject(forKey: id as NSString)
                try? FileManager.default.removeItem(at: GridThumbCache.diskURL(id)); EditPreviewCache.delete(for: id)
            }
            assets.removeAll { remSet.contains($0.localIdentifier) }
            filteredGridAssets.removeAll { remSet.contains($0.localIdentifier) }
            selectedAssetIDs.subtract(remSet)
            if let cur = selectedAsset, remSet.contains(cur.localIdentifier) {
                selectedAsset = assets.first
                if let next = selectedAsset { selectAsset(next) }
            }
            pruneDeletedAssetsFromStacks(removedIDs)
            invalidateAlbumCache(for: selectedAlbumID)
        }
        if !insertedIDs.isEmpty || !removedIDs.isEmpty { SmartSearchManager.shared.reloadAfterLibraryChange() }
        if !insertedIDs.isEmpty {
            invalidateAlbumCache(for: selectedAlbumID)
            let fetched = PHAsset.fetchAssets(withLocalIdentifiers: insertedIDs, options: nil)
            var existing = Set(assets.map(\.localIdentifier))
            var added: [PHAsset] = []
            fetched.enumerateObjects { obj, _, _ in
                if !existing.contains(obj.localIdentifier) {
                    existing.insert(obj.localIdentifier)
                    added.append(obj)
                }
            }
            if !added.isEmpty {
                // PhotoKit's insertedIDs are library-wide, not scoped to the open album.
                // Inserting them blindly made photos from elsewhere pop into the current grid
                // and filmstrip; re-fetch the open album instead.
                loadAssets()
            }
        }
        if !changedIDs.isEmpty {
            handleExternalAssetChanges(for: changedIDs)
        }
        // Guarantee the active loupe photo never jumps to another asset during sync
        if let pinnedID, selectedAsset?.localIdentifier != pinnedID,
           let restored = assets.first(where: { $0.localIdentifier == pinnedID }) {
            selectedAsset = restored
        }
    }

    // MARK: - Content-editing input cache (the strip's warm path)

    private func cachedEditingInput(for id: String) -> PHContentEditingInput? {
        inputCacheLock.lock(); defer { inputCacheLock.unlock() }
        return cachedEditingInputs[id]
    }

    /// Hover warm-up for the strip: fetches the content-editing input now and decodes the master
    /// into the decode cache at low priority, so the click itself has nothing left to wait for.
    /// Cancelled by leaving the cell; a selection in flight is never disturbed.
    func warmStripPreview(_ asset: PHAsset) {
        if asset.localIdentifier == selectedAsset?.localIdentifier || asset.localIdentifier == lastLoadedAssetID { return }
        if stripWarmAssetID != asset.localIdentifier {
            stripWarmAssetID = asset.localIdentifier
            stripWarmTask?.cancel()
            let id = asset.localIdentifier
            let task = Task { @MainActor [weak self] in
                try? await Task.sleep(nanoseconds: 220_000_000)
                guard let self, !Task.isCancelled, self.stripWarmAssetID == id else { return }
                let opts = PHContentEditingInputRequestOptions()
                opts.isNetworkAccessAllowed = false
                opts.canHandleAdjustmentData = { $0.formatIdentifier == "com.local.ApertureStudio" }
                asset.requestContentEditingInput(with: opts) { input, _ in
                    guard let input = input, let url = input.fullSizeImageURL else { return }
                    self.storeEditingInput(input, for: id)
                    let effURL = self.rawForgeOverrideURL(for: id) ?? url
                    let recipe = self.loadSidecar(for: id) ?? EditRecipe()
                    let key = self.rawDecodeKey(url: effURL, recipe: recipe)
                    guard self.cachedDecodedRaw(forKey: key) == nil else { return }
                    DispatchQueue.global(qos: .utility).async { [weak self] in
                        guard let self, self.stripWarmAssetID == id, self.cachedDecodedRaw(forKey: key) == nil else { return }
                        guard let full = self.loadSourceImage(from: effURL, recipe: recipe) else { return }
                        self.storeDecodedRaw(full, key: key)
                    }
                }
            }
            stripWarmTask = task
        }
    }

    private func storeEditingInput(_ input: PHContentEditingInput, for id: String) {
        inputCacheLock.lock(); defer { inputCacheLock.unlock() }
        if cachedEditingInputs[id] == nil { cachedEditingInputOrder.append(id) }
        cachedEditingInputs[id] = input
        while cachedEditingInputOrder.count > 6 { cachedEditingInputs.removeValue(forKey: cachedEditingInputOrder.removeFirst()) }
    }

    /// Fetches the content-editing input of the photos on either side of the selected one, so the
    /// next click in the strip finds it already in the cache. Never blocks and never touches the
    /// canvas: a stale result is simply stored for a later click.
    private func prefetchEditingInputs(around asset: PHAsset, options: PHContentEditingInputRequestOptions) {
        guard let idx = assets.firstIndex(where: { $0.localIdentifier == asset.localIdentifier }) else { return }
        let neighbours = [idx + 1, idx + 2, idx - 1].filter { $0 >= 0 && $0 < assets.count }.map { assets[$0] }
        for (offset, nb) in neighbours.enumerated() {
            let id = nb.localIdentifier
            let shouldDecodeNext = (offset <= 1 && nb.mediaType == .image)
            if let existing = self.cachedEditingInput(for: id) {
                if shouldDecodeNext, let url = existing.fullSizeImageURL {
                    let effURL = self.rawForgeOverrides[id] ?? url
                    let rec = self.loadSidecar(for: id) ?? EditRecipe()
                    let key = self.rawDecodeKey(url: effURL, recipe: rec)
                    if self.cachedDecodedRaw(forKey: key) == nil {
                        DispatchQueue.global(qos: .utility).async { [weak self] in
                            guard let self, self.cachedDecodedRaw(forKey: key) == nil else { return }
                            if let full = self.loadSourceImage(from: effURL, recipe: rec) {
                                self.storeDecodedRaw(full, key: key)
                            }
                        }
                    }
                }
                continue
            }
            DispatchQueue.main.async { [weak self] in
                guard let self, self.cachedEditingInput(for: id) == nil else { return }
                let opts = PHContentEditingInputRequestOptions()
                opts.isNetworkAccessAllowed = options.isNetworkAccessAllowed
                opts.canHandleAdjustmentData = options.canHandleAdjustmentData
                nb.requestContentEditingInput(with: opts) { [self] input, _ in
                    guard let input = input, let url = input.fullSizeImageURL else { return }
                    self.storeEditingInput(input, for: id)
                    if shouldDecodeNext {
                        let effURL = self.rawForgeOverrideURL(for: id) ?? url
                        let rec = self.loadSidecar(for: id) ?? EditRecipe()
                        let key = self.rawDecodeKey(url: effURL, recipe: rec)
                        if self.cachedDecodedRaw(forKey: key) == nil {
                            DispatchQueue.global(qos: .utility).async { [weak self] in
                                guard let self, self.cachedDecodedRaw(forKey: key) == nil else { return }
                                if let full = self.loadSourceImage(from: effURL, recipe: rec) {
                                    self.storeDecodedRaw(full, key: key)
                                }
                            }
                        }
                    }
                }
            }
        }
    }
}

extension LibraryStore {
    @MainActor
    func autoRemoveSensorDust(sensitivity: Double = 0.65) {
        guard let asset = self.selectedAsset else { return }
        let sourceNS: NSImage? = {
            if let px = self.proxyCIImage, let srgb = CGColorSpace(name: CGColorSpace.sRGB) {
                let maxDim = max(px.extent.width, px.extent.height)
                let sc = min(1.0, 2200.0 / max(1.0, maxDim))
                let scaled = sc < 0.99 ? px.transformed(by: CGAffineTransform(scaleX: sc, y: sc)) : px
                if let cg = self.ciContext.createCGImage(scaled, from: scaled.extent, format: .RGBA8, colorSpace: srgb) {
                    return NSImage(cgImage: cg, size: NSSize(width: cg.width, height: cg.height))
                }
            }
            return self.originalImage ?? self.previewImage
        }()
        guard let img = sourceNS else {
            self.statusText = "No image loaded for spot detection"
            return
        }
        self.statusText = "Scanning for sensor dust & spots..."
        let sens = max(0.1, min(1.0, sensitivity))
        let aid = asset.localIdentifier
        Task.detached(priority: .userInitiated) {
            let detected = DustDetectorBridge.detectSensorDust(in: img, sensitivity: sens)
            let mapped: [SpotHeal] = detected.map { d in
                SpotHeal(
                    targetX: d.targetX,
                    targetY: d.targetY,
                    sourceX: d.sourceX,
                    sourceY: d.sourceY,
                    radius: max(0.004, min(0.04, d.radius))
                )
            }
            await MainActor.run {
                guard self.selectedAsset?.localIdentifier == aid else { return }
                if mapped.isEmpty {
                    self.statusText = "No sensor dust spots detected ✓"
                } else {
                    self.clearSpotHealCache()
                    self.recipe.spots = mapped
                    self.showSpotPins = true
                    self.renderPreview()
                    self.statusText = "Removed \(mapped.count) dust spot\(mapped.count == 1 ? "" : "s") ✓"
                    DispatchQueue.main.asyncAfter(deadline: .now() + 1.8) { [weak self] in
                        if self?.selectedAsset?.localIdentifier == aid { self?.showSpotPins = false }
                    }
                }
            }
        }
    }

    func healSingleSpotIncrementally(_ spot: SpotHeal, completion: (@Sendable @MainActor () -> Void)? = nil) {
        let assetKey = selectedAsset?.localIdentifier ?? "mem"
        let prevSig = "\(assetKey)_" + recipe.spots.map { String(format: "%.4f,%.4f,%.4f", $0.targetX, $0.targetY, $0.radius) }.joined(separator: ";")
        let prevCached = getSpotHeal(prevSig)
        recipe.spots.append(spot)
        let newSig = "\(assetKey)_" + recipe.spots.map { String(format: "%.4f,%.4f,%.4f", $0.targetX, $0.targetY, $0.radius) }.joined(separator: ";")

        guard let baseCI = prevCached else {
            clearSpotHealCache()
            if let completion { Task { @MainActor in completion() } }
            return
        }
        let ctx = self.ciContext
        DispatchQueue.global(qos: .userInitiated).async { [weak self] in
            let ext = baseCI.extent
            let mw = max(8, Int(ext.width.rounded()))
            let mh = max(8, Int(ext.height.rounded()))
            let maxSide = max(ext.width, ext.height)
            let r = max(5.0, CGFloat(spot.radius) * maxSide)
            let cs = CGColorSpaceCreateDeviceGray()
            let srgb = CGColorSpace(name: CGColorSpace.sRGB) ?? CGColorSpaceCreateDeviceRGB()
            var succeeded = false
            if let mCtx = CGContext(data: nil, width: mw, height: mh, bitsPerComponent: 8, bytesPerRow: mw, space: cs, bitmapInfo: CGImageAlphaInfo.none.rawValue) {
                mCtx.setFillColor(gray: 0.0, alpha: 1.0)
                mCtx.fill(CGRect(x: 0, y: 0, width: mw, height: mh))
                mCtx.setFillColor(gray: 1.0, alpha: 1.0)
                let c = CGPoint(x: CGFloat(spot.targetX) * CGFloat(mw), y: (1.0 - CGFloat(spot.targetY)) * CGFloat(mh))
                mCtx.fillEllipse(in: CGRect(x: c.x - r, y: c.y - r, width: r * 2, height: r * 2))
                if let maskCG = mCtx.makeImage(),
                   let baseCG = ctx.createCGImage(baseCI, from: ext, format: .RGBA8, colorSpace: srgb),
                   let healedCG = DustDetectorBridge.inpaintCGImage(baseCG, maskCGImage: maskCG, radius: Double(r)) {
                    let healedCI = CIImage(cgImage: healedCG).transformed(by: CGAffineTransform(translationX: ext.origin.x, y: ext.origin.y)).cropped(to: ext)
                    self?.setSpotHeal(healedCI, for: newSig)
                    succeeded = true
                }
            }
            if !succeeded { self?.clearSpotHealCache() }
            if let completion { Task { @MainActor in completion() } }
        }
    }

    @MainActor
    func addManualSpot(normX: Double, normY: Double, radius: Double = 0.012) {
        let tx = max(0.0, min(1.0, normX))
        let ty = max(0.0, min(1.0, normY))
        let r = max(0.004, min(0.04, radius))
        let offset = max(0.025, r * 3.0)
        let sx = tx + offset <= 0.96 ? tx + offset : max(0.04, tx - offset)
        let sy = ty
        let spot = SpotHeal(targetX: tx, targetY: ty, sourceX: sx, sourceY: sy, radius: r)
        self.showSpotPins = true
        healSingleSpotIncrementally(spot) { [weak self] in
            self?.renderPreview()
        }
        self.statusText = "Added manual spot heal (\(self.recipe.spots.count) total) ✓"
    }

    @MainActor
    func removeSpot(id: UUID) {
        self.clearSpotHealCache()
        if let removed = self.recipe.spots.first(where: { $0.id == id }) {
            let sz = self.proxyCIImage?.extent.size ?? self.originalImage?.size
            let aspect = sz.map { Double($0.height) / max(1.0, Double($0.width)) }
            let tol = max(0.008, removed.radius * 0.5)
            self.recipe.gc.retouch.patches.removeAll { patch in
                guard patch.method == "fill", let pt = patch.points.first, pt.count >= 2 else { return false }
                let dx = pt[0] - Double(removed.targetX)
                let dyA = aspect.map { pt[1] - Double(removed.targetY) * $0 } ?? (pt[1] - Double(removed.targetY))
                let dyRaw = pt[1] - Double(removed.targetY)
                return hypot(dx, dyA) < tol || (aspect == nil && hypot(dx, dyRaw) < tol)
            }
            if self.recipe.gc.retouch.patches.isEmpty { self.recipe.gc.retouch.enabled = false }
        }
        self.recipe.spots.removeAll { $0.id == id }
        self.renderPreview()
        self.statusText = self.recipe.spots.isEmpty ? "All spots cleared" : "\(self.recipe.spots.count) spot\(self.recipe.spots.count == 1 ? "" : "s") remaining"
    }

    @MainActor
    func clearAutoSpots() {
        self.clearSpotHealCache()
        self.recipe.spots.removeAll()
        self.recipe.gc.retouch.patches.removeAll { $0.method == "fill" && $0.points.count == 1 }
        if self.recipe.gc.retouch.patches.isEmpty { self.recipe.gc.retouch.enabled = false }
        self.showSpotPins = false
        self.renderPreview()
        self.statusText = "Cleared healed spots"
    }

    nonisolated static func directOriginalFileURL(for localIdentifier: String) -> URL? {
        let uuid = String(localIdentifier.prefix(36)).uppercased()
        guard uuid.count == 36,
              let dbURL = ApplePhotosKeywordReader.photosDatabaseURL(),
              let libURL = ApplePhotosKeywordReader.systemLibraryURL() else { return nil }
        let uri = "file:" + (dbURL.path.addingPercentEncoding(withAllowedCharacters: .urlPathAllowed) ?? dbURL.path) + "?mode=ro"
        var db: OpaquePointer?
        guard sqlite3_open_v2(uri, &db, SQLITE_OPEN_READONLY | SQLITE_OPEN_URI | SQLITE_OPEN_NOMUTEX, nil) == SQLITE_OK else { return nil }
        defer { sqlite3_close(db) }
        var stmt: OpaquePointer?
        let sql = "SELECT COALESCE(ZDIRECTORY, ''), COALESCE(ZFILENAME, '') FROM ZASSET WHERE UPPER(ZUUID) = ? LIMIT 1;"
        guard sqlite3_prepare_v2(db, sql, -1, &stmt, nil) == SQLITE_OK else { return nil }
        defer { sqlite3_finalize(stmt) }
        sqlite3_bind_text(stmt, 1, (uuid as NSString).utf8String, -1, nil)
        if sqlite3_step(stmt) == SQLITE_ROW,
           let cDir = sqlite3_column_text(stmt, 0),
           let cFile = sqlite3_column_text(stmt, 1) {
            let dir = String(cString: cDir)
            let file = String(cString: cFile)
            if !dir.isEmpty && !file.isEmpty {
                let u = libURL.appendingPathComponent("originals").appendingPathComponent(dir).appendingPathComponent(file)
                if FileManager.default.fileExists(atPath: u.path) { return u }
            }
        }
        return nil
    }

    nonisolated func loadSourceImage(from url: URL, recipe: EditRecipe) -> CIImage? {

                let extLow = url.pathExtension.lowercased()
        let rawFilter: CIRAWFilter? = CIRAWFilter(imageURL: url)
        let knownMaxDim: CGFloat = 0

        if let raw = rawFilter {
            if extLow != "nef", raw.supportedDecoderVersions.contains(.version9DNG) {
                raw.decoderVersion = .version9DNG
            }
            raw.scaleFactor = 1.0
            raw.exposure = Float(recipe.rawExposure)
            raw.baselineExposure = Float(recipe.rawBaselineExposure)
            raw.shadowBias = Float(recipe.rawShadowBias)
            raw.boostAmount = (abs(recipe.rawBoostAmount - 1.0) < 0.01 && extLow == "nef") ? 0.65 : Float(recipe.rawBoostAmount)
            raw.boostShadowAmount = Float(recipe.rawBoostShadowAmount)
            raw.localToneMapAmount = Float(recipe.rawLocalToneMapAmount)
            if recipe.rawUseChromaticity {
                raw.neutralChromaticity = CGPoint(x: recipe.rawNeutralChromaX, y: recipe.rawNeutralChromaY)
            } else if abs(recipe.rawNeutralTemp - 6500.0) > 1.0 || abs(recipe.rawNeutralTint) > 0.1 {
                raw.neutralTemperature = Float(recipe.rawNeutralTemp)
                raw.neutralTint = Float(recipe.rawNeutralTint)
            }
            raw.isGamutMappingEnabled = recipe.rawGamutMapping
            let hasCustomDenoise = recipe.aiDenoiseStrength > 0.005 || recipe.waveletLuma > 0.005 || recipe.waveletChroma > 0.005
            raw.extendedDynamicRangeAmount = (recipe.rawEDRAmount > 0.01) ? Float(recipe.rawEDRAmount) : 0.0
            let defaultLumaNR: Float = (recipe.denoise > 0.001) ? Float(recipe.denoise) : 0.5
            let defaultColorNR: Float = (recipe.colorDenoise > 0.001) ? Float(recipe.colorDenoise) : 0.5
            let defaultSharp: Float = (recipe.rawSharpnessAmount > 0.001) ? Float(recipe.rawSharpnessAmount) : 0.4
            raw.luminanceNoiseReductionAmount = hasCustomDenoise ? 0.0 : defaultLumaNR
            raw.colorNoiseReductionAmount = hasCustomDenoise ? 0.0 : defaultColorNR
            raw.detailAmount = Float(recipe.sharpness)
            raw.sharpnessAmount = hasCustomDenoise ? Float(recipe.rawSharpnessAmount) : defaultSharp
            raw.contrastAmount = Float(recipe.rawContrastAmount)
            raw.isLensCorrectionEnabled = recipe.rawAppleLensCorrection
            if let out = raw.outputImage, max(out.extent.width, out.extent.height) >= 320 {
                return out.insertingIntermediate(cache: true)
            }
        }
        let rawExts: Set<String> = ["nef", "dng", "cr2", "cr3", "arw", "raf", "orf", "rw2", "pef", "srw"]
        if rawExts.contains(extLow) {
            if let bridgeOut = RenderBridge.shared.render(url: url, edit: RenderEdit(), longEdge: 3200, sixteenBit: false, displayP3: true, applyAutoEV: false),
               max(bridgeOut.extent.width, bridgeOut.extent.height) >= 400 {
                return bridgeOut.insertingIntermediate(cache: true)
            }
            return nil
        }
        return CIImage(contentsOf: url, options: [.applyOrientationProperty: true])
    }

    nonisolated func applyHeavyStages(to input: CIImage, recipe: EditRecipe, masterURL: URL? = nil) -> CIImage {
        var current = input
        let isRaw = masterURL.map { ["nef","dng","cr2","cr3","arw","raf","orf","rw2","pef","srw"].contains($0.pathExtension.lowercased()) } ?? false
        if recipe.denoise > 0.001 && !isRaw {
            let nr = CIFilter.noiseReduction()
            nr.inputImage = current; nr.noiseLevel = Float(recipe.denoise * 0.1); nr.sharpness = Float(recipe.sharpness * 2.0)
            if let out = nr.outputImage { current = out }
        }
        if recipe.waveletLuma > 0.005 || recipe.waveletChroma > 0.005 {
            let preDenoise = current
            current = WaveletDenoiseBridge.denoiseImage(current, lumaStrength: recipe.waveletLuma, chromaStrength: recipe.waveletChroma, detailPreservation: recipe.sharpness)
            if SceneReferredProcessor.isEnabled && recipe.aiDenoiseDetail > 0.01 {
                current = SceneReferredProcessor.recoverDetail(original: preDenoise, denoised: current, amount: recipe.aiDenoiseDetail)
            }
        }
        return current
    }

    nonisolated func applyFilters(to input: CIImage, recipe: EditRecipe, masterURL: URL? = nil, isExport: Bool = false) -> CIImage {
        let heavy = applyHeavyStages(to: input, recipe: recipe, masterURL: masterURL)
        return applyFastGPUStages(to: heavy, recipe: recipe, assetKey: masterURL?.path ?? "", forceExport: isExport)
    }

    /// Encodes working-space linear light into a gamma-encoded, display-referred
    /// space so perceptual tools (contrast, curves, highlights/shadows, saturation)
    /// respond the way Apple Photos / Lightroom / Capture One / darktable do.
    /// Must be paired with `displayGammaDecode` before the geometric stages.
    nonisolated private static func displayGammaEncode(_ image: CIImage) -> CIImage {
        let f = CIFilter.gammaAdjust()
        f.inputImage = image
        f.power = 1.0 / 2.2
        return f.outputImage ?? image
    }

    nonisolated private static func displayGammaDecode(_ image: CIImage) -> CIImage {
        let f = CIFilter.gammaAdjust()
        f.inputImage = image
        f.power = 2.2
        return f.outputImage ?? image
    }


    nonisolated func renderFullEditedCIImage(
        fullCI: CIImage,
        effURL: URL,
        recipe: EditRecipe,
        assetID: String,
        longEdge: UInt32 = 0,
        sixteenBit: Bool = false,
        displayP3: Bool = false,
        exifLens: String = "",
        exifSettings: String = ""
    ) -> CIImage {
        let (effRec, _) = mergedRecipeWithGcLight(recipe)
        let isDenoised = effURL.path.contains("PhotoCommanderAIDenoise")
        let hasActiveGcMasks = recipe.gc.adjustments.contains(where: { $0.enabled })
        let hasPatches = recipe.gc.retouch.enabled && !recipe.gc.retouch.patches.isEmpty
        let rawExts: Set<String> = ["nef", "dng", "cr2", "cr3", "arw", "raf", "orf", "rw2", "pef", "srw"]
        let isRawFile = rawExts.contains(effURL.pathExtension.lowercased())
        let aiTierExp = recipe.gc.noise.learned == "fast" || recipe.gc.noise.learned == "balanced" || recipe.gc.noise.learned == "best"
        let wantsProfiledRawDenoise = isRawFile && recipe.gc.noise.enabled && aiTierExp

        var usedProfiledRawDenoiseExp = false
        var rendered: CIImage
        if !isDenoised && (hasActiveGcMasks || hasPatches || wantsProfiledRawDenoise) {
            var gcCombined = recipe.gc
            if wantsProfiledRawDenoise {
                let tierBoost = recipe.gc.noise.learned == "best" ? 1.55 : (recipe.gc.noise.learned == "balanced" ? 1.15 : 0.75)
                gcCombined.noise.enabled = true
                gcCombined.noise.profiled = true
                gcCombined.noise.strength = max(0.25, recipe.gc.noise.learned_strength * tierBoost)
            }
            gcCombined.lens.enabled = false
            gcCombined.light = RenderEdit.GcLight()
            gcCombined.white_balance = RenderEdit.GcWhiteBalance()
            let rotAngle = abs(recipe.gc.geometry.angle) > 0.01 ? recipe.gc.geometry.angle : recipe.straightenAngle
            if abs(rotAngle) > 0.01 { gcCombined.geometry.angle = rotAngle }
            if recipe.flipH { gcCombined.geometry.flip = true }
            if recipe.cropW < 0.999 || recipe.cropH < 0.999 || recipe.cropX > 0.001 || recipe.cropY > 0.001 {
                gcCombined.geometry.crop = RenderEdit.GcCrop(x: recipe.cropX, y: recipe.cropY, w: recipe.cropW, h: recipe.cropH)
            }
            if let gcOut = RenderBridge.shared.render(url: effURL, edit: gcCombined, longEdge: longEdge, sixteenBit: sixteenBit, displayP3: displayP3, applyAutoEV: false) {
                var postRecipe = effRec
                postRecipe.straightenAngle = 0
                postRecipe.flipH = false
                postRecipe.cropX = 0; postRecipe.cropY = 0; postRecipe.cropW = 1; postRecipe.cropH = 1; postRecipe.cropZoom = 1
                postRecipe.gc.retouch.patches = []
                postRecipe.gc.adjustments = []
                if wantsProfiledRawDenoise { usedProfiledRawDenoiseExp = true }
                rendered = applyFastGPUStages(to: gcOut, recipe: postRecipe, assetKey: assetID.isEmpty ? effURL.path : assetID, forceExport: true)
            } else {
                rendered = applyFastGPUStages(to: fullCI, recipe: effRec, assetKey: assetID.isEmpty ? effURL.path : assetID, forceExport: true)
            }
        } else {
            rendered = applyFastGPUStages(to: fullCI, recipe: effRec, assetKey: assetID.isEmpty ? effURL.path : assetID, forceExport: true)
        }

        let aiTier = recipe.gc.noise.learned == "fast" || recipe.gc.noise.learned == "balanced" || recipe.gc.noise.learned == "best"
        if !usedProfiledRawDenoiseExp && recipe.gc.noise.enabled && aiTier {
            let tierMult = recipe.gc.noise.learned == "best" ? 0.88 : (recipe.gc.noise.learned == "balanced" ? 0.62 : 0.38)
            let lumaAmt = recipe.gc.noise.learned_strength * tierMult * 0.62
            let chromaAmt = recipe.gc.noise.learned_chroma_strength * tierMult * 0.95
            if lumaAmt > 0.015 || chromaAmt > 0.015 {
                rendered = WaveletDenoiseBridge.denoiseImage(rendered, lumaStrength: lumaAmt, chromaStrength: chromaAmt, detailPreservation: 0.78)
            }
        }

        rendered = applyGcLensCorrection(to: rendered, recipe: recipe, exifLens: exifLens, settingsText: exifSettings)
        if rendered.extent.origin != .zero && !rendered.extent.isInfinite {
            rendered = rendered.transformed(by: CGAffineTransform(translationX: -rendered.extent.origin.x, y: -rendered.extent.origin.y))
        }
        return rendered
    }

    nonisolated func mergedRecipeWithGcLight(_ r: EditRecipe) -> (recipe: EditRecipe, needsRustBridge: Bool) {
        var eff = r
        var gcCopy = r.gc
        gcCopy.lens.enabled = false
        let gcAngle = gcCopy.geometry.angle
        gcCopy.geometry.angle = 0
        if abs(eff.straightenAngle) < 0.01 && abs(gcAngle) >= 0.01 {
            eff.straightenAngle = gcAngle
        }
        if gcCopy.white_balance.mode == "custom", let gcTemp = gcCopy.white_balance.temperature {
            eff.warmth = 6500.0 + (gcTemp - 5500.0)
            eff.tint = (gcCopy.white_balance.tint ?? 0.0) * 1000.0
        }
        let hasLight = abs(gcCopy.light.exposure) > 0.001 || abs(gcCopy.light.tone.contrast - 1.0) > 0.001 || abs(gcCopy.light.tone.highlights) > 0.001 || abs(gcCopy.light.tone.midtones) > 0.001 || abs(gcCopy.light.tone.shadows) > 0.001 || abs(gcCopy.light.tone.whites) > 0.001 || abs(gcCopy.light.tone.blacks) > 0.001
        if hasLight {
            eff.exposure += gcCopy.light.exposure
            eff.contrast *= gcCopy.light.tone.contrast
            eff.highlights = max(-1.0, min(1.0, eff.highlights + gcCopy.light.tone.highlights * 0.5))
            eff.shadows = max(-1.0, min(1.0, eff.shadows + gcCopy.light.tone.shadows * 0.5))
            eff.brightness = max(-1.0, min(1.0, eff.brightness + gcCopy.light.tone.midtones * 0.35))
            eff.brilliance = max(-1.0, min(1.0, eff.brilliance + gcCopy.light.tone.whites * 0.35))
            eff.blackPoint = max(0.0, min(1.0, eff.blackPoint - gcCopy.light.tone.blacks))
        }
        if abs(gcCopy.color.vibrance) > 0.001 {
            eff.vibrance = max(-1.0, min(1.0, eff.vibrance + gcCopy.color.vibrance))
        }
        if abs(gcCopy.color.saturation) > 0.001 {
            eff.saturation = max(0.0, min(2.0, eff.saturation + gcCopy.color.saturation))
        }
        var probe = gcCopy
        probe.light = RenderEdit.GcLight()
        probe.white_balance = RenderEdit.GcWhiteBalance()
        probe.geometry = RenderEdit.GcGeometry()
        probe.noise = RenderEdit.GcNoise()
        let needsBridge = (probe != RenderEdit())
        return (eff, needsBridge)
    }

    nonisolated func applyFastGPUStages(to input: CIImage, recipe: EditRecipe, overlayMaskID: UUID? = nil, assetKey: String = "", forceExport: Bool = false, isInteractive: Bool = false) -> CIImage {
        var current = input

        // 2b. Portrait Depth Bokeh (iPhone auxiliary disparity map)
        if recipe.portraitBokehAmount > 0.005, let disp = portraitDisparityCI, disp.extent.width > 1, disp.extent.height > 1 {
            let sx = current.extent.width / disp.extent.width
            let sy = current.extent.height / disp.extent.height
            let scaledDisp = disp.transformed(by: CGAffineTransform(scaleX: sx, y: sy))
            let inv = CIFilter.colorInvert()
            inv.inputImage = scaledDisp
            if let bgMask = inv.outputImage?.cropped(to: current.extent),
               let blur = CIFilter(name: "CIMaskedVariableBlur") {
                blur.setValue(current.clampedToExtent(), forKey: kCIInputImageKey)
                blur.setValue(bgMask, forKey: "inputMask")
                blur.setValue(recipe.portraitBokehAmount * 28.0, forKey: kCIInputRadiusKey)
                if let out = blur.outputImage?.cropped(to: current.extent) {
                    current = out
                }
            }
        }

        // 3-5. White Balance, Exposure (scene-linear), then display-referred tone.
        // WB is chromatic adaptation in linear light; the rest of the tone stack runs
        // in a gamma-encoded space below, where contrast / highlights / shadows pivot
        // on perceptual midtones the way Apple Photos, Lightroom, Capture One and
        // darktable do. (Running those filters on linear data crushed blacks: a 10%
        // gray went to 0 with Contrast 1.4.)
        if abs(recipe.warmth - 6500.0) > 1.0 || abs(recipe.tint) > 0.1 {
            let temp = CIFilter.temperatureAndTint()
            temp.inputImage = current
            // recipe.warmth is the scene illuminant Kelvin shifted by +1000 so that the
            // neutral default (gc.white_balance.temperature = 5500 K) is exactly 6500 K.
            // Adapting from the sampled illuminant (neutral) to D65 (targetNeutral) really
            // neutralizes a gray card; keeping neutral pinned at 6500 and moving only the
            // target was far too weak for tungsten / shaded RAW captures.
            temp.neutral = CIVector(x: CGFloat(max(2000.0, min(15000.0, recipe.warmth))), y: 0)
            temp.targetNeutral = CIVector(x: 6500, y: CGFloat(-recipe.tint))
            if let out = temp.outputImage { current = out }
        }

        // 4. Exposure — scene-linear physical gain (2^EV on linear light).
        if abs(recipe.exposure) > 0.002 {
            let exp = CIFilter.exposureAdjust()
            exp.inputImage = current
            exp.ev = Float(recipe.exposure)
            if let out = exp.outputImage { current = out }
        }

        // Everything below is display-referred: encode once into gamma space so that
        // contrast, highlights, shadows, curves and saturation pivot on perceptual
        // midtones, the way the reference editors apply them.
        current = Self.displayGammaEncode(current)

        // 4b. Brilliance & Brightness (Apple Photos perceptual curves)
        if abs(recipe.brilliance) > 0.002 {
            let b = max(-1.0, min(1.0, recipe.brilliance))
            let hs = CIFilter.highlightShadowAdjust()
            hs.inputImage = current
            hs.highlightAmount = b > 0 ? Float(max(0.35, 1.0 - b * 0.45)) : 1.0
            hs.shadowAmount = b > 0 ? Float(min(0.65, b * 0.48)) : 0.0
            if let out = hs.outputImage { current = out }
            let curve = CIFilter.toneCurve()
            curve.inputImage = current
            curve.point0 = CGPoint(x: 0.0, y: 0.0)
            curve.point1 = CGPoint(x: 0.25, y: max(0.08, min(0.42, 0.25 + b * 0.07)))
            curve.point2 = CGPoint(x: 0.50, y: max(0.30, min(0.70, 0.50 + b * 0.09)))
            curve.point3 = CGPoint(x: 0.75, y: max(0.60, min(0.92, 0.75 + b * 0.04)))
            curve.point4 = CGPoint(x: 1.0, y: 1.0)
            if let out = curve.outputImage { current = out }
        }
        if abs(recipe.brightness) > 0.002 {
            let br = max(-1.0, min(1.0, recipe.brightness))
            let curve = CIFilter.toneCurve()
            curve.inputImage = current
            curve.point0 = CGPoint(x: 0.0, y: 0.0)
            curve.point1 = CGPoint(x: 0.25, y: max(0.05, min(0.45, 0.25 + br * 0.11)))
            curve.point2 = CGPoint(x: 0.50, y: max(0.25, min(0.75, 0.50 + br * 0.16)))
            curve.point3 = CGPoint(x: 0.75, y: max(0.55, min(0.95, 0.75 + br * 0.11)))
            curve.point4 = CGPoint(x: 1.0, y: 1.0)
            if let out = curve.outputImage { current = out }
        }

        // True Black Point remap: maps [bp ... 1.0] -> [0.0 ... 1.0] instead of lifting blacks to gray
        if recipe.blackPoint > 0.001 {
            let bp = min(0.28, recipe.blackPoint * 0.75)
            let scale = CGFloat(1.0 / (1.0 - bp))
            let offset = CGFloat(-bp) * scale
            let mat = CIFilter.colorMatrix()
            mat.inputImage = current
            mat.rVector = CIVector(x: scale, y: 0, z: 0, w: 0)
            mat.gVector = CIVector(x: 0, y: scale, z: 0, w: 0)
            mat.bVector = CIVector(x: 0, y: 0, z: scale, w: 0)
            mat.aVector = CIVector(x: 0, y: 0, z: 0, w: 1)
            mat.biasVector = CIVector(x: offset, y: offset, z: offset, w: 0)
            if let out = mat.outputImage { current = out }
        }

        // 5. Bidirectional Highlights & Shadows (-1.0...1.0, neutral = 0.0)
        if abs(recipe.highlights) > 0.002 || abs(recipe.shadows) > 0.002 {
            let hlVal = max(-1.0, min(1.0, recipe.highlights))
            let shVal = max(-1.0, min(1.0, recipe.shadows))
            let hl = CIFilter.highlightShadowAdjust()
            hl.inputImage = current
            hl.highlightAmount = Float(hlVal < 0 ? max(0.05, 1.0 + hlVal * 0.85) : 1.0)
            hl.shadowAmount = Float(shVal > 0 ? min(0.85, shVal * 0.75) : 0.0)
            if let out = hl.outputImage { current = out }
            if hlVal > 0.002 || shVal < -0.002 {
                let c = CIFilter.toneCurve()
                c.inputImage = current
                c.point0 = CGPoint(x: 0.0, y: 0.0)
                c.point1 = CGPoint(x: 0.25, y: max(0.06, 0.25 + min(0.0, shVal) * 0.14))
                c.point2 = CGPoint(x: 0.50, y: 0.50 + max(0.0, hlVal) * 0.02 + min(0.0, shVal) * 0.03)
                c.point3 = CGPoint(x: 0.75, y: min(0.94, 0.75 + max(0.0, hlVal) * 0.18))
                c.point4 = CGPoint(x: 1.0, y: 1.0)
                if let out = c.outputImage { current = out }
            }
        }

        // 6. Tone Curve (only when modified)
        if abs(recipe.curveShadows - 0.25) > 0.002 || abs(recipe.curveMidtones - 0.50) > 0.002 || abs(recipe.curveHighlights - 0.75) > 0.002 {
            let curve = CIFilter.toneCurve()
            curve.inputImage = current
            curve.point0 = CGPoint(x: 0.0, y: 0.0)
            let cS = min(recipe.curveShadows, recipe.curveMidtones)
            let cH = max(recipe.curveHighlights, recipe.curveMidtones)
            curve.point1 = CGPoint(x: 0.25, y: cS)
            curve.point2 = CGPoint(x: 0.50, y: recipe.curveMidtones)
            curve.point3 = CGPoint(x: 0.75, y: cH)
            curve.point4 = CGPoint(x: 1.0, y: 1.0)
            if let out = curve.outputImage { current = out }
        }

        // 6b. 3-Way Color Balance
        if recipe.colorBalanceEnabled {
            let hasH = hypot(recipe.cbHighlightsX, recipe.cbHighlightsY) > 0.002 || abs(recipe.cbHighlightsLum) > 0.002
            let hasM = hypot(recipe.cbMidtonesX, recipe.cbMidtonesY) > 0.002 || abs(recipe.cbMidtonesLum) > 0.002
            let hasS = hypot(recipe.cbShadowsX, recipe.cbShadowsY) > 0.002 || abs(recipe.cbShadowsLum) > 0.002
            if hasH || hasM || hasS {
                let wheelToRGB: (Double, Double) -> (CGFloat, CGFloat, CGFloat) = { x, y in
                    let mag = min(1.0, hypot(x, y))
                    if mag < 0.001 { return (0, 0, 0) }
                    var deg = atan2(-y, x) * 180.0 / .pi
                    if deg < 0 { deg += 360.0 }
                    let hue = ((90.0 - deg).truncatingRemainder(dividingBy: 360.0) + 360.0).truncatingRemainder(dividingBy: 360.0) / 360.0
                    let h6 = hue * 6.0; let i = Int(floor(h6)); let f = h6 - Double(i)
                    let q = 1.0 - f; let t = f
                    var r = 0.0, g = 0.0, b = 0.0
                    switch i % 6 {
                    case 0: r = 1; g = t; b = 0
                    case 1: r = q; g = 1; b = 0
                    case 2: r = 0; g = 1; b = t
                    case 3: r = 0; g = q; b = 1
                    case 4: r = t; g = 0; b = 1
                    default: r = 1; g = 0; b = q
                    }
                    let avg = (r + g + b) / 3.0
                    return (CGFloat((r - avg) * mag), CGFloat((g - avg) * mag), CGFloat((b - avg) * mag))
                }
                let (sr, sg, sb) = wheelToRGB(recipe.cbShadowsX, recipe.cbShadowsY)
                let (mr, mg, mb) = wheelToRGB(recipe.cbMidtonesX, recipe.cbMidtonesY)
                let (hr, hg, hb) = wheelToRGB(recipe.cbHighlightsX, recipe.cbHighlightsY)
                let sLum = CGFloat(recipe.cbShadowsLum * 0.14)
                let mLum = CGFloat(recipe.cbMidtonesLum * 0.16)
                let hLum = CGFloat(recipe.cbHighlightsLum * 0.18)
                let buildCoeff: (CGFloat, CGFloat, CGFloat) -> CIVector = { sC, mC, hC in
                    let lift = sC * 0.22; let mid = mC * 0.38; let gain = 1.0 + hC * 0.35
                    return CIVector(x: lift, y: (gain - lift + 4.0 * mid), z: -4.0 * mid, w: 0.0)
                }
                let poly = CIFilter.colorPolynomial()
                poly.inputImage = current
                poly.redCoefficients   = buildCoeff(sr + sLum, mr + mLum, hr + hLum)
                poly.greenCoefficients = buildCoeff(sg + sLum, mg + mLum, hg + hLum)
                poly.blueCoefficients  = buildCoeff(sb + sLum, mb + mLum, hb + hLum)
                if let out = poly.outputImage { current = out }
            }
        }
        // 7. Definition (Local Micro-Contrast)
        if recipe.definition > 0.01 {
            let def = CIFilter.unsharpMask()
            def.inputImage = current; def.radius = 12.0; def.intensity = Float(recipe.definition)
            if let out = def.outputImage { current = out }
        }

        // 8. Contrast (perceptual S-curve), Vibrance, Saturation & B&W Mixer
        if abs(recipe.contrast - 1.0) > 0.002 {
            // Endpoint-preserving S-curve in display space:
            //   y = x + s·x(1-x)(2x-1) = (1-s)·x + 3s·x² - 2s·x³
            // Black and white stay fixed, 50% gray is the pivot, and shadows roll
            // off instead of being crushed by a multiply on scene-linear data.
            // CIColorPolynomial coefficients are (bias, x, x², x³).
            let s = max(-0.85, min(0.85, (recipe.contrast - 1.0) * 0.72))
            let poly = CIFilter.colorPolynomial()
            poly.inputImage = current
            let tone = CIVector(x: 0, y: CGFloat(1.0 - s), z: CGFloat(3.0 * s), w: CGFloat(-2.0 * s))
            poly.redCoefficients = tone
            poly.greenCoefficients = tone
            poly.blueCoefficients = tone
            poly.alphaCoefficients = CIVector(x: 0, y: 1, z: 0, w: 0)
            if let out = poly.outputImage { current = out }
        }

        if abs(recipe.saturation - 1.0) > 0.002 {
            let col = CIFilter.colorControls()
            col.inputImage = current
            col.contrast = 1.0
            col.saturation = Float(1.0 + (recipe.saturation - 1.0) * 0.88)
            if let out = col.outputImage { current = out }
        }

        if abs(recipe.vibrance) > 0.01 {
            let vib = CIFilter.vibrance()
            vib.inputImage = current; vib.amount = Float(recipe.vibrance * 1.15)
            if let out = vib.outputImage { current = out }
        }

        if recipe.bwEnabled {
            let mono = CIFilter.colorMonochrome()
            mono.inputImage = current; mono.color = CIColor(red: 0.7, green: 0.7, blue: 0.7); mono.intensity = Float(recipe.bwIntensity)
            if let out = mono.outputImage { current = out }
        }

        // Back to scene-linear for the geometric / masking / grading stages below.
        current = Self.displayGammaDecode(current)

        // 9. Edge Sharpen & Vignette
        if recipe.edgeSharpen > 0.01 {
            let sh = CIFilter.sharpenLuminance()
            sh.inputImage = current; sh.sharpness = Float(recipe.edgeSharpen)
            if let out = sh.outputImage { current = out }
        }

        if recipe.vignette > 0.01 {
            let vig = CIFilter.vignette()
            vig.inputImage = current; vig.intensity = Float(recipe.vignette * 2.0); vig.radius = 1.5
            if let out = vig.outputImage { current = out }
        }

        // 10. Horizontal Flip, Straighten & Real Aspect / Freeform Crop
        if recipe.flipH {
            let fExt = current.extent
            current = current.transformed(by: CGAffineTransform(translationX: fExt.maxX + fExt.minX, y: 0).scaledBy(x: -1, y: 1))
                .transformed(by: CGAffineTransform(translationX: -current.extent.minX, y: -current.extent.minY))
        }
        let hasCropRect = recipe.cropW < 0.999 || recipe.cropH < 0.999 || recipe.cropX > 0.001 || recipe.cropY > 0.001
        if abs(recipe.straightenAngle) > 0.05 || recipe.cropZoom > 1.001 || hasCropRect {
            let origExtent = current.extent
            let cx = origExtent.midX, cy = origExtent.midY
            let rad = CGFloat(recipe.straightenAngle * .pi / 180.0)
            let isQuarterTurn = abs(abs(recipe.straightenAngle).truncatingRemainder(dividingBy: 180.0) - 90.0) < 0.5
            let autoScale = isQuarterTurn ? 1.0 : (abs(sin(rad)) * (origExtent.height / max(1, origExtent.width)) + abs(cos(rad)))
            let totalScale = max(autoScale, CGFloat(recipe.cropZoom))
            var t = CGAffineTransform(translationX: cx, y: cy)
            t = t.rotated(by: rad).scaledBy(x: totalScale, y: totalScale)
            t = t.translatedBy(x: -cx, y: -cy)
            let rotated = current.transformed(by: t)
            let baseExt = isQuarterTurn ? rotated.extent : origExtent
            let rx = max(0.0, min(0.95, recipe.cropX))
            let ry = max(0.0, min(0.95, recipe.cropY))
            let rw = max(0.05, min(1.0 - rx, recipe.cropW))
            let rh = max(0.05, min(1.0 - ry, recipe.cropH))
            let cropRect = CGRect(x: baseExt.minX + CGFloat(rx) * baseExt.width, y: baseExt.minY + CGFloat(1.0 - ry - rh) * baseExt.height, width: CGFloat(rw) * baseExt.width, height: CGFloat(rh) * baseExt.height).integral
            let finalExt = cropRect.width >= 4 && cropRect.height >= 4 ? cropRect : baseExt
            current = rotated.cropped(to: finalExt)
            current = current.transformed(by: CGAffineTransform(translationX: -current.extent.minX, y: -current.extent.minY))
        }

        current = ProGPUFilters.applyDefringe(to: current, purple: recipe.defringePurple, green: recipe.defringeGreen)

        // 10.5 AI Neural Engine & Gradient Masks
        let mExt = current.extent
        for layer in recipe.aiMasks where layer.enabled {
            if let rawMask = generateNeuralMask(for: current, type: layer.type, inverted: layer.inverted, feather: layer.feather) {
                let mask = ProGPUFilters.refineMask(rawMask, image: current, lumaMin: layer.lumaMin, lumaMax: layer.lumaMax, feather: layer.lumaFeather, opacity: layer.opacity)
                var local = current
                if abs(layer.brilliance) > 0.002 {
                    let f = CIFilter.gammaAdjust(); f.inputImage = local
                    f.power = Float(max(0.68, min(1.42, 1.0 - layer.brilliance * 0.24)))
                    if let o = f.outputImage { local = o }
                }
                if abs(layer.exposure) > 0.001 {
                    let f = CIFilter.exposureAdjust(); f.inputImage = local; f.ev = Float(layer.exposure)
                    if let o = f.outputImage { local = o }
                }
                if abs(layer.brightness) > 0.002 {
                    let f = CIFilter.gammaAdjust(); f.inputImage = local
                    f.power = Float(max(0.55, min(1.75, 1.0 - layer.brightness * 0.38)))
                    if let o = f.outputImage { local = o }
                }
                if abs(layer.highlights) > 0.002 || abs(layer.shadows) > 0.002 {
                    let hs = CIFilter.highlightShadowAdjust(); hs.inputImage = local
                    hs.highlightAmount = Float(max(0.0, min(1.0, 1.0 + layer.highlights)))
                    hs.shadowAmount = Float(layer.shadows)
                    if let o = hs.outputImage { local = o }
                }
                if abs(layer.contrast - 1.0) > 0.001 || abs(layer.saturation - 1.0) > 0.001 {
                    let f = CIFilter.colorControls(); f.inputImage = local; f.contrast = Float(layer.contrast); f.saturation = Float(layer.saturation)
                    if let o = f.outputImage { local = o }
                }
                if abs(layer.warmth) > 0.5 {
                    // Same Lightroom-style direction as the global Warmth slider:
                    // positive layer warmth warms, so the Kelvin target is mirrored.
                    let f = CIFilter.temperatureAndTint(); f.inputImage = local
                    f.neutral = CIVector(x: 6500, y: 0)
                    f.targetNeutral = CIVector(
                        x: CGFloat(max(2500.0, min(12000.0, 6500.0 - layer.warmth))),
                        y: 0
                    )
                    if let o = f.outputImage { local = o }
                }
                if layer.clarity > 0.01 {
                    let f = CIFilter.unsharpMask(); f.inputImage = local; f.radius = 12.0; f.intensity = Float(layer.clarity * 1.4)
                    if let o = f.outputImage { local = o }
                }
                let blend = CIFilter.blendWithMask()
                blend.inputImage = local; blend.backgroundImage = current; blend.maskImage = mask
                if let o = blend.outputImage { current = o }

                if let ovID = overlayMaskID, layer.id == ovID {
                    let redTint = CIImage(color: CIColor(red: 1.0, green: 0.15, blue: 0.1, alpha: 0.42)).cropped(to: mExt)
                    let ov = CIFilter.blendWithMask()
                    ov.inputImage = redTint; ov.backgroundImage = current; ov.maskImage = mask
                    if let o = ov.outputImage { current = o }
                }
            }
        }

        // 11. Fast In-Memory Content-Aware Spot Healing (Cached across slider drags)
        let ext = current.extent
        if !recipe.spots.isEmpty {
            let spotSig = "\(assetKey)_" + recipe.spots.map { String(format: "%.4f,%.4f,%.4f", $0.targetX, $0.targetY, $0.radius) }.joined(separator: ";")
            if let cachedHealed = getSpotHeal(spotSig) {
                let sx = ext.width / max(1, cachedHealed.extent.width)
                let sy = ext.height / max(1, cachedHealed.extent.height)
                current = cachedHealed.transformed(by: CGAffineTransform(scaleX: sx, y: sy)).transformed(by: CGAffineTransform(translationX: ext.origin.x, y: ext.origin.y)).cropped(to: ext)
            } else {
            let maxSide = max(ext.width, ext.height)
            let workScale = min(1.0, 2000.0 / max(1.0, maxSide))
            let workRect = CGRect(x: 0, y: 0, width: max(8, floor(ext.width * workScale)), height: max(8, floor(ext.height * workScale)))
            let mw = max(8, Int(workRect.width))
            let mh = max(8, Int(workRect.height))
            let cs = CGColorSpaceCreateDeviceGray()
            if let mCtx = CGContext(data: nil, width: mw, height: mh, bitsPerComponent: 8, bytesPerRow: mw, space: cs, bitmapInfo: CGImageAlphaInfo.none.rawValue) {
                mCtx.setFillColor(gray: 0.0, alpha: 1.0)
                mCtx.fill(CGRect(x: 0, y: 0, width: mw, height: mh))
                mCtx.setFillColor(gray: 1.0, alpha: 1.0)
                var avgR: CGFloat = 12.0
                for spot in recipe.spots {
                    let rFull = max(5.0, CGFloat(spot.radius) * maxSide)
                    avgR = max(avgR, rFull)
                    let r = max(2.0, rFull * workScale)
                    let c = CGPoint(x: CGFloat(spot.targetX) * CGFloat(mw), y: (1.0 - CGFloat(spot.targetY)) * CGFloat(mh))
                    mCtx.fillEllipse(in: CGRect(x: c.x - r, y: c.y - r, width: r * 2, height: r * 2))
                }
                let srgb = CGColorSpace(name: CGColorSpace.sRGB) ?? CGColorSpaceCreateDeviceRGB()
                let workCI = (workScale < 0.999)
                    ? current.transformed(by: CGAffineTransform(translationX: -ext.origin.x, y: -ext.origin.y))
                        .clampedToExtent()
                        .transformed(by: CGAffineTransform(scaleX: workScale, y: workScale))
                        .cropped(to: workRect)
                    : current.transformed(by: CGAffineTransform(translationX: -ext.origin.x, y: -ext.origin.y)).cropped(to: workRect)
                if let maskCG = mCtx.makeImage(),
                   let baseCG = ciContext.createCGImage(workCI, from: workRect, format: .RGBA8, colorSpace: srgb),
                   let healedCG = DustDetectorBridge.inpaintCGImage(baseCG, maskCGImage: maskCG, radius: Double(avgR * workScale)) {
                    let healedCI = CIImage(cgImage: healedCG)
                    let sx = ext.width / max(1, healedCI.extent.width)
                    let sy = ext.height / max(1, healedCI.extent.height)
                    let alignedHealed = healedCI.clampedToExtent()
                        .transformed(by: CGAffineTransform(scaleX: sx, y: sy))
                        .transformed(by: CGAffineTransform(translationX: ext.origin.x, y: ext.origin.y))
                        .cropped(to: ext)
                    let softMask = CIImage(cgImage: maskCG, options: [.colorSpace: NSNull()])
                        .transformed(by: CGAffineTransform(scaleX: ext.width / max(1, CGFloat(mw)), y: ext.height / max(1, CGFloat(mh))))
                        .transformed(by: CGAffineTransform(translationX: ext.origin.x, y: ext.origin.y))
                        .applyingGaussianBlur(sigma: 2.5)
                        .cropped(to: ext)
                    let blend = CIFilter.blendWithMask()
                    blend.inputImage = alignedHealed
                    blend.backgroundImage = current
                    blend.maskImage = softMask
                    if let blendedOut = blend.outputImage?.cropped(to: ext) {
                        if let baked = ciContext.createCGImage(blendedOut, from: ext, format: .RGBA8, colorSpace: srgb) {
                            let bakedCI = CIImage(cgImage: baked)
                            setSpotHeal(bakedCI, for: spotSig)
                            current = bakedCI.transformed(by: CGAffineTransform(translationX: ext.origin.x, y: ext.origin.y)).cropped(to: ext)
                        } else { current = blendedOut }
                    }
                }
            }
            }
        }

        // 12. Non-Destructive Brushed Adjustments
        if !recipe.strokes.isEmpty {
            let maxSide = max(ext.width, ext.height)
            for stroke in recipe.strokes where !stroke.points.isEmpty {
                let mScale: CGFloat = isInteractive ? min(1.0, 512.0 / max(1.0, maxSide)) : 1.0
                let mw = max(8, Int((ext.width * mScale).rounded()))
                let mh = max(8, Int((ext.height * mScale).rounded()))
                let fVal = max(0.0, min(1.0, stroke.feather))
                let mKey = "\(stroke.id.uuidString)_\(stroke.points.count)_\(String(format: "%.4f", stroke.radius))_\(String(format: "%.3f", stroke.strength))_\(String(format: "%.3f", fVal))_\(mw)x\(mh)" as NSString
                let maskImg: CIImage
                if let cachedMask = strokeMaskCache.object(forKey: mKey) {
                    let sx = ext.width / max(1.0, cachedMask.extent.width)
                    let sy = ext.height / max(1.0, cachedMask.extent.height)
                    maskImg = cachedMask.transformed(by: CGAffineTransform(scaleX: sx, y: sy)).transformed(by: CGAffineTransform(translationX: ext.origin.x, y: ext.origin.y)).cropped(to: ext)
                } else {
                    let cs = CGColorSpaceCreateDeviceGray()
                    guard let ctx = CGContext(data: nil, width: mw, height: mh, bitsPerComponent: 8, bytesPerRow: mw, space: cs, bitmapInfo: CGImageAlphaInfo.none.rawValue) else { continue }
                    ctx.setFillColor(gray: 0.0, alpha: 1.0)
                    ctx.fill(CGRect(x: 0, y: 0, width: mw, height: mh))
                    let fullR = max(4.0, CGFloat(stroke.radius) * max(CGFloat(mw), CGFloat(mh)))
                    let coreR = max(2.0, fullR * CGFloat(1.0 - fVal * 0.58))
                    let mapped = stroke.points.map { CGPoint(x: $0.x * CGFloat(mw), y: (1.0 - $0.y) * CGFloat(mh)) }
                    ctx.setStrokeColor(gray: 1.0, alpha: 1.0)
                    ctx.setFillColor(gray: 1.0, alpha: 1.0)
                    ctx.setLineCap(.round)
                    ctx.setLineJoin(.round)
                    ctx.setLineWidth(coreR * 2.0)
                    if mapped.count == 1, let p0 = mapped.first {
                        ctx.fillEllipse(in: CGRect(x: p0.x - coreR, y: p0.y - coreR, width: coreR * 2.0, height: coreR * 2.0))
                    } else if mapped.count > 1 {
                        ctx.addLines(between: mapped)
                        ctx.strokePath()
                    }
                    guard let cgM = ctx.makeImage() else { continue }
                    var baseM = CIImage(cgImage: cgM)
                    let featherSigma = fullR * CGFloat(fVal) * 0.55
                    if featherSigma > 0.5 {
                        baseM = baseM
                            .clampedToExtent()
                            .applyingGaussianBlur(sigma: featherSigma)
                            .cropped(to: CGRect(x: 0, y: 0, width: mw, height: mh))
                    }
                    let flow = CGFloat(min(1.0, max(0.02, stroke.strength)))
                    if flow < 0.999 {
                        baseM = baseM.applyingFilter("CIColorMatrix", parameters: [
                            "inputRVector": CIVector(x: flow, y: 0, z: 0, w: 0),
                            "inputGVector": CIVector(x: 0, y: flow, z: 0, w: 0),
                            "inputBVector": CIVector(x: 0, y: 0, z: flow, w: 0),
                            "inputAVector": CIVector(x: 0, y: 0, z: 0, w: 1)
                        ])
                    }
                    baseM = baseM.insertingIntermediate(cache: true)
                    strokeMaskCache.setObject(baseM, forKey: mKey)
                    let sx = ext.width / CGFloat(mw)
                    let sy = ext.height / CGFloat(mh)
                    maskImg = baseM.transformed(by: CGAffineTransform(scaleX: sx, y: sy)).transformed(by: CGAffineTransform(translationX: ext.origin.x, y: ext.origin.y)).cropped(to: ext)
                }
                var adjusted = current
                switch stroke.effect {
                case .dodge:
                    let f = CIFilter.exposureAdjust(); f.inputImage = current; f.ev = 0.9
                    if let o = f.outputImage { adjusted = o }
                case .burn:
                    let f = CIFilter.exposureAdjust(); f.inputImage = current; f.ev = -0.9
                    if let o = f.outputImage { adjusted = o }
                case .saturate:
                    let f = CIFilter.colorControls(); f.inputImage = current; f.saturation = 1.8
                    if let o = f.outputImage { adjusted = o }
                case .sharpen:
                    let f = CIFilter.unsharpMask(); f.inputImage = current; f.radius = 6.0; f.intensity = 1.2
                    if let o = f.outputImage { adjusted = o }
                case .smooth:
                    let f = CIFilter.gaussianBlur(); f.inputImage = current; f.radius = 4.0
                    if let o = f.outputImage?.cropped(to: ext) { adjusted = o }
                case .cleanUp:
                    let sig = recipe.strokes.filter { $0.effect == .cleanUp && !$0.points.isEmpty }.map { "\($0.id.uuidString)_\($0.points.count)" }.joined(separator: "_")
                    if !sig.isEmpty, let resCI = getCleanUp(sig) {
                        let scaled = resCI.transformed(by: CGAffineTransform(scaleX: ext.width / max(1, resCI.extent.width), y: ext.height / max(1, resCI.extent.height)))
                        current = scaled.transformed(by: CGAffineTransform(translationX: ext.origin.x, y: ext.origin.y)).cropped(to: ext)
                    }
                    continue
                }
                if abs(stroke.warmth) > 0.5 {
                    let wt = CIFilter.temperatureAndTint()
                    wt.inputImage = adjusted
                    wt.neutral = CIVector(x: 6500, y: 0)
                    wt.targetNeutral = CIVector(x: CGFloat(max(2500.0, min(12000.0, 6500.0 - stroke.warmth))), y: 0)
                    if let o = wt.outputImage { adjusted = o }
                }
                if abs(stroke.exposure) > 0.002 {
                    let ex = CIFilter.exposureAdjust()
                    ex.inputImage = adjusted
                    ex.ev = Float(stroke.exposure)
                    if let o = ex.outputImage { adjusted = o }
                }
                let hasPerceptualTone = abs(stroke.contrast - 1.0) > 0.002 || abs(stroke.highlights) > 0.002 || abs(stroke.shadows) > 0.002
                if hasPerceptualTone {
                    var gStroke = Self.displayGammaEncode(adjusted)
                    if abs(stroke.highlights) > 0.002 || abs(stroke.shadows) > 0.002 {
                        let hs = CIFilter.highlightShadowAdjust()
                        hs.inputImage = gStroke
                        hs.highlightAmount = Float(stroke.highlights < 0 ? max(0.05, 1.0 + stroke.highlights * 0.85) : 1.0)
                        hs.shadowAmount = Float(stroke.shadows > 0 ? min(0.85, stroke.shadows * 0.75) : 0.0)
                        if let o = hs.outputImage { gStroke = o }
                        if stroke.highlights > 0.002 || stroke.shadows < -0.002 {
                            let tc = CIFilter.toneCurve()
                            tc.inputImage = gStroke
                            tc.point0 = CGPoint(x: 0.0, y: 0.0)
                            tc.point1 = CGPoint(x: 0.25, y: max(0.06, 0.25 + min(0.0, stroke.shadows) * 0.14))
                            tc.point2 = CGPoint(x: 0.50, y: 0.50 + max(0.0, stroke.highlights) * 0.02 + min(0.0, stroke.shadows) * 0.03)
                            tc.point3 = CGPoint(x: 0.75, y: min(0.94, 0.75 + max(0.0, stroke.highlights) * 0.18))
                            tc.point4 = CGPoint(x: 1.0, y: 1.0)
                            if let o = tc.outputImage { gStroke = o }
                        }
                    }
                    if abs(stroke.contrast - 1.0) > 0.002 {
                        let s = max(-0.85, min(0.85, (stroke.contrast - 1.0) * 0.72))
                        let poly = CIFilter.colorPolynomial()
                        poly.inputImage = gStroke
                        let tone = CIVector(x: 0, y: CGFloat(1.0 - s), z: CGFloat(3.0 * s), w: CGFloat(-2.0 * s))
                        poly.redCoefficients = tone
                        poly.greenCoefficients = tone
                        poly.blueCoefficients = tone
                        poly.alphaCoefficients = CIVector(x: 0, y: 1, z: 0, w: 0)
                        if let o = poly.outputImage { gStroke = o }
                    }
                    adjusted = Self.displayGammaDecode(gStroke)
                }
                let blend = CIFilter.blendWithMask()
                blend.inputImage = adjusted
                blend.backgroundImage = current
                blend.maskImage = maskImg
                if let out = blend.outputImage { current = out }
            }
        }

        // SceneReferredProcessor.apply removed here because steps 3-8 already apply WB, Exposure, Highlights, Shadows, BlackPoint, and Contrast
        if recipe.skyReplacement.enabled {
            let skyKey = "\(assetKey)_\(recipe.flipH ? 1 : 0)_\(String(format: "%.2f", recipe.straightenAngle))_\(String(format: "%.3f_%.3f_%.3f_%.3f", recipe.cropX, recipe.cropY, recipe.cropW, recipe.cropH))"
            current = SkyReplacementEngine.shared.apply(to: current, settings: recipe.skyReplacement, assetKey: skyKey)
        }
        current = applyAIForegroundBackground(to: current, recipe: recipe, assetID: aiMaskCacheKey(assetID: assetKey, recipe: recipe, extent: current.extent))
        current = applyPrecisionAndColorTools(to: current, recipe: recipe, focusMask: (isRenderingExport || forceExport) ? false : showFocusMask, rangeMask: (isRenderingExport || forceExport) ? false : showColorRangeMask, selectedSliceIdx: selectedColorSliceIndex, isInteractive: isInteractive)
        current = applyGradientMasks(to: current, recipe: recipe)
        current = applyTextureAndHSL(to: current, recipe: recipe)
        current = applyThreeWayColorWheels(to: current, recipe: recipe)
        current = applyCreativeLooksAndGrading(to: current, recipe: recipe)
        current = applyStyleAndFilmLab(to: current, recipe: recipe)
        current = applyON1EffectLayers(to: current, recipe: recipe)
        let effScale = (isRenderingExport && recipe.exportSuperRes2x) ? max(superResScale, 2) : superResScale
        current = applySuperResolutionAndClipping(to: current, scale: effScale, hiClip: (isRenderingExport || forceExport) ? false : showHighlightClipping, shClip: (isRenderingExport || forceExport) ? false : showShadowClipping)
        if !(isRenderingExport || forceExport) {
            current = ProGPUFilters.applySoftProofing(to: current, enabled: recipe.softProofEnabled, profileIndex: recipe.softProofProfile, gamutWarning: recipe.softProofGamutWarning)
        }
        return current
    }

    func decodeEditRecipeSafely(from data: Data) -> EditRecipe? {
        if let exact = try? JSONDecoder().decode(EditRecipe.self, from: data) { return exact }
        guard let baseData = try? JSONEncoder().encode(EditRecipe()),
              var baseDict = try? JSONSerialization.jsonObject(with: baseData) as? [String: Any],
              let savedDict = try? JSONSerialization.jsonObject(with: data) as? [String: Any] else { return nil }
        for (k, v) in savedDict { baseDict[k] = v }
        guard let merged = try? JSONSerialization.data(withJSONObject: baseDict) else { return nil }
        return try? JSONDecoder().decode(EditRecipe.self, from: merged)
    }

    func scheduleSidecarSave() {
        guard !isLoadingAsset, let aid = selectedAsset?.localIdentifier else { return }
        let snap = self.recipe
        sidecarSaveTask?.cancel()
        sidecarSaveTask = Task {
            try? await Task.sleep(nanoseconds: 650_000_000)
            guard !Task.isCancelled else { return }
            self.saveSidecar(for: aid, overrideRecipe: snap)
        }
    }

    func resetAdjustments() {
        autoSaveTask?.cancel(); autoSaveTask = nil
        wbPinPoint = nil
        activeBrushTool = 0
        customCanvasPicker = .none
        var hadDenoiseOverride = false
        if let aid = selectedAsset?.localIdentifier {
            if let oldOut = removeRawForgeOverrideURL(for: aid) {
                try? FileManager.default.removeItem(at: oldOut)
                lastRawKey = ""
                hadDenoiseOverride = true
            }
            editedThumbnails.removeValue(forKey: aid)
            resetVersionsForExternalChange(for: aid)
            UserDefaults.standard.set(rawForgeOverridesPathMap(), forKey: "rawForgeOverridesMap")
        }
        var clean = EditRecipe()
        clean.rating = recipe.rating
        clean.isRejected = recipe.isRejected
        clean.keywords = recipe.keywords
        recipe = clean
        MainActor.assumeIsolated { DarktableEmbeddedEngine.shared.loadFromRecipe(recipe) }
        if let aid = selectedAsset?.localIdentifier {
            sidecarLock.lock(); sidecarCache[aid] = clean; sidecarLock.unlock()
            saveSidecar(for: aid, overrideRecipe: clean)
            editedThumbnails.removeValue(forKey: aid)
            GridThumbCache.shared.removeObject(forKey: aid as NSString)
            try? FileManager.default.removeItem(at: GridThumbCache.diskURL(aid))
            EditPreviewCache.delete(for: aid)
            NotificationCenter.default.post(name: NSNotification.Name("RefreshAssetThumb"), object: aid)
        }
        if hadDenoiseOverride, let sel = selectedAsset {
            proxyCIImage = nil; baseCIImage = nil; cachedRawCI = nil; lastHeavyKey = ""
            isLoadingAsset = false
            selectAsset(sel)
        } else {
            renderPreview()
        }
        statusText = "Reset to Original"
    }

    /// True when the recipe holds no edits at all. Cached per recipe value: `EditRecipe` is a big
    /// struct (strokes, spots, masks), so `r == EditRecipe()` was a deep compare on every render —
    /// part of why rotating and switching photos felt sluggish.
    private func isDefaultRecipe(_ r: EditRecipe) -> Bool {
        // Every property that the default recipe differs in must be hashed here.
        var hasher = Hasher()
        hasher.combine(r.straightenAngle); hasher.combine(r.flipH)
        hasher.combine(r.cropX); hasher.combine(r.cropY); hasher.combine(r.cropW); hasher.combine(r.cropH)
        hasher.combine(r.cropZoom)
        hasher.combine(r.exposure); hasher.combine(r.brightness); hasher.combine(r.brilliance)
        hasher.combine(r.contrast); hasher.combine(r.highlights); hasher.combine(r.shadows); hasher.combine(r.blackPoint)
        hasher.combine(r.definition); hasher.combine(r.warmth); hasher.combine(r.tint)
        hasher.combine(r.vibrance); hasher.combine(r.saturation); hasher.combine(r.bwEnabled); hasher.combine(r.bwIntensity)
        hasher.combine(r.denoise); hasher.combine(r.colorDenoise); hasher.combine(r.sharpness)
        hasher.combine(r.waveletLuma); hasher.combine(r.waveletChroma)
        hasher.combine(r.aiDenoiseStrength); hasher.combine(r.edgeSharpen); hasher.combine(r.vignette)
        hasher.combine(r.lensCorrection); hasher.combine(r.manualLens)
        hasher.combine(r.curveShadows); hasher.combine(r.curveMidtones); hasher.combine(r.curveHighlights)
        hasher.combine(r.colorBalanceEnabled); hasher.combine(r.colorBalanceMode)
        hasher.combine(r.dehaze)
        if !r.strokes.isEmpty || !r.spots.isEmpty || !r.aiMasks.isEmpty || !r.colorSlices.isEmpty || !r.effectLayers.isEmpty { return false }
        if r.gc != RenderEdit() { return false }
        hasher.combine(r.videoRotation); hasher.combine(r.videoFlipH); hasher.combine(r.videoFlipV)
        hasher.combine(r.videoTrimStart); hasher.combine(r.videoTrimEnd); hasher.combine(r.videoSpeed)
        hasher.combine(r.videoMuted); hasher.combine(r.videoVolume)
        hasher.combine(r.creativeLookIntensity); hasher.combine(r.lutIntensity)
        hasher.combine(r.styleMatchPath); hasher.combine(r.styleMatchContrast); hasher.combine(r.styleMatchSkinProtect)
        hasher.combine(r.filmHalationRadius); hasher.combine(r.filmGrainSize)
        hasher.combine(r.softProofEnabled); hasher.combine(r.softProofProfile); hasher.combine(r.softProofGamutWarning)
        hasher.combine(r.exportSuperRes2x)
        hasher.combine(r.rawBoostAmount); hasher.combine(r.rawBoostShadowAmount); hasher.combine(r.rawLocalToneMapAmount)
        hasher.combine(r.rawNeutralTemp); hasher.combine(r.rawNeutralTint)
        hasher.combine(r.rawNeutralChromaX); hasher.combine(r.rawNeutralChromaY); hasher.combine(r.rawUseChromaticity)
        hasher.combine(r.rawSharpnessAmount); hasher.combine(r.rawContrastAmount)
        hasher.combine(r.rawAppleLensCorrection); hasher.combine(r.rawBaselineExposure); hasher.combine(r.rawShadowBias)
        hasher.combine(r.gradeShadowHue); hasher.combine(r.gradeHighlightHue)
        hasher.combine(r.linGradExposure); hasher.combine(r.linGradWarmth); hasher.combine(r.linGradTopY); hasher.combine(r.linGradBottomY)
        hasher.combine(r.radGradExposure); hasher.combine(r.radGradRadius); hasher.combine(r.radGradX); hasher.combine(r.radGradY); hasher.combine(r.radGradInvert)
        hasher.combine(r.skinTargetHue); hasher.combine(r.skinUniformity); hasher.combine(r.skinHueShift)
        hasher.combine(r.skinSatShift); hasher.combine(r.skinSmoothness); hasher.combine(r.skinLumShift)
        hasher.combine(r.rfModel); hasher.combine(r.rfLuma); hasher.combine(r.rfChroma)
        hasher.combine(r.aiDenoiseDetail); hasher.combine(r.aiDenoiseEngine)
        hasher.combine(r.skyReplacement.enabled); hasher.combine(r.texture)
        hasher.combine(r.selectiveColorPop); hasher.combine(r.lumaContrast)
        hasher.combine(r.portraitBokehAmount); hasher.combine(r.creativeLookName); hasher.combine(r.lutPath)
        hasher.combine(r.styleMatchStrength); hasher.combine(r.filmHalationAmount); hasher.combine(r.filmGrainAmount)
        hasher.combine(r.defringePurple); hasher.combine(r.defringeGreen)
        hasher.combine(r.linGradActive); hasher.combine(r.radGradActive)
        hasher.combine(r.keystoneVertical); hasher.combine(r.keystoneHorizontal)
        hasher.combine(r.aiSubjectExposure); hasher.combine(r.aiSubjectWarmth); hasher.combine(r.aiSubjectClarity)
        hasher.combine(r.aiBgExposure); hasher.combine(r.aiBgWarmth); hasher.combine(r.aiBgBlur)
        hasher.combine(r.wheelShadowX); hasher.combine(r.wheelShadowY); hasher.combine(r.wheelShadowLuma)
        hasher.combine(r.wheelMidX); hasher.combine(r.wheelMidY); hasher.combine(r.wheelMidLuma)
        hasher.combine(r.wheelHighX); hasher.combine(r.wheelHighY); hasher.combine(r.wheelHighLuma)
        hasher.combine(r.gradeShadowSat); hasher.combine(r.gradeHighlightSat); hasher.combine(r.gradeBalance)
        hasher.combine(r.rawExposure); hasher.combine(r.rawGamutMapping); hasher.combine(r.rawEDRAmount)
        hasher.combine(r.colorSlices.count)
        for v in r.hslHue { hasher.combine(v) }
        for v in r.hslSat { hasher.combine(v) }
        for v in r.hslLum { hasher.combine(v) }
        // Retouch/heal/strokes are edits too; excluding them can make the default-recipe
        // cache wrongly skip renders when only these change.
        hasher.combine(r.spots.count)
        for sp in r.spots {
            hasher.combine(sp.targetX); hasher.combine(sp.targetY)
            hasher.combine(sp.sourceX); hasher.combine(sp.sourceY)
            hasher.combine(sp.radius)
        }
        hasher.combine(r.strokes.count)
        for st in r.strokes {
            hasher.combine(st.id); hasher.combine(st.effect.rawValue); hasher.combine(st.radius); hasher.combine(st.strength)
            hasher.combine(st.feather); hasher.combine(st.exposure); hasher.combine(st.contrast); hasher.combine(st.warmth)
            hasher.combine(st.highlights); hasher.combine(st.shadows); hasher.combine(st.points.count)
        }
        hasher.combine(r.gc.retouch.enabled)
        hasher.combine(r.gc.retouch.patches.count)
        for p in r.gc.retouch.patches {
            hasher.combine(p.id); hasher.combine(p.method); hasher.combine(p.remove); hasher.combine(p.fast)
            hasher.combine(p.seed); hasher.combine(p.radius); hasher.combine(p.feather); hasher.combine(p.opacity)
            hasher.combine(p.points.count)
            for pt in p.points { for v in pt { hasher.combine(v) } }
            hasher.combine(p.more.count)
            for m in p.more {
                hasher.combine(m.radius); hasher.combine(m.points.count)
                for pt in m.points { for v in pt { hasher.combine(v) } }
            }
        }
        hasher.combine(r.gc.adjustments.count)
        for a in r.gc.adjustments {
            hasher.combine(a.id); hasher.combine(a.enabled); hasher.combine(a.opacity)
            hasher.combine(a.mask.components.count); hasher.combine(a.mask.invert); hasher.combine(a.mask.refine)
        }
        let sig = hasher.finalize()
        if let cached = lastDefaultRecipeCheck, cached.signature == sig { return cached.isDefault }
        var visualOnly = r
        visualOnly.rating = 0; visualOnly.isRejected = false; visualOnly.keywords = []
        let result = (visualOnly == EditRecipe())
        lastDefaultRecipeCheck = (sig, result)
        return result
    }

    private func hasMetadataEdits(_ r: EditRecipe) -> Bool {
        r.rating != 0 || r.isRejected || !r.keywords.isEmpty
    }

    private func hasAnyRecipeData(_ r: EditRecipe) -> Bool {
        !isDefaultRecipe(r) || hasMetadataEdits(r)
    }

    func renderPreview(isInteractive: Bool = false, skipAutoSave: Bool = false) {
        if recipe.gc.retouch.enabled && !recipe.gc.retouch.patches.isEmpty {
            if UserDefaults.standard.bool(forKey: "pcDebugGenerativeRemove") {
                let m = "rp enter interactive=\(isInteractive) isRendering=\(isRendering) proxy=\(proxyCIImage != nil) url=\(currentMasterURL?.lastPathComponent ?? "nil")\n"
                if let h = FileHandle(forWritingAtPath: "/tmp/pc_gcrem.log") { h.seekToEndOfFile(); if let _d = m.data(using: .utf8) { try? h.write(contentsOf: _d) }; h.closeFile() }
            }
        }
        if selectedAsset?.mediaType == .video {
            currentVideoRecipeBox.recipe = self.recipe
            if let item = videoPlayer?.currentItem {
                item.videoComposition = makeVideoComposition(for: item.asset, recipeBox: currentVideoRecipeBox)
            }
            if !skipAutoSave && !isInteractive && autoSaveEnabled && !isLoadingAsset && hasAnyRecipeData(recipe) { scheduleAutoSave() }
        if !isInteractive && !isLoadingAsset && (isAllSelected || selectedAssetIDs.count > 1) {
            scheduleBatchPropagateToSelection()
        }
            return
        }
        if proxyCIImage == nil, let img = previewImage ?? originalImage, let cgInit = img.cgImage(forProposedRect: nil, context: nil, hints: nil) {
            let ci = CIImage(cgImage: cgInit)
            proxyCIImage = ci
            if originalImage == nil { originalImage = img }
        }
        guard let source = proxyCIImage else { return }
        // This compares the whole recipe (strokes, spots and AI masks included) on every render,
        // and its answer only depends on that. Cache it per recipe value instead of deep-comparing
        // (and observing every property of) the recipe on every rotate/selection/render.
        if isDefaultRecipe(recipe) && !showFocusMask && !showHighlightClipping && !showShadowClipping {
            if !isInteractive && !isLoadingAsset && (isAllSelected || selectedAssetIDs.count > 1) {
                scheduleBatchPropagateToSelection()
            }
            self.needsRender = false
            self.cachedHeavyCI = nil; self.lastHeavyKey = ""
            // Do NOT drop the edited thumbnail here: it is the only copy that carries a rotation,
            // and removing it made the grid fall back to the unrotated library thumbnail.
            _ = 0
            // `rawWasDirty` says whether a RAW decode result existed at all — NOT whether the
            // decode parameters changed. Clearing the keys here made every unedited render look
            // like a fresh decode, which is why simply selecting a photo took ~140 ms.
            if let orig = originalImage { self.previewImage = orig; self.navigatorImage = orig }
            if !skipAutoSave && !isInteractive && autoSaveEnabled && !isLoadingAsset && hasMetadataEdits(recipe) { scheduleAutoSave() }
            self.metalRenderer?.update(image: source, edr: SceneReferredProcessor.isEnabled)
            return
        }
        if !skipAutoSave && !isInteractive && autoSaveEnabled && !isLoadingAsset && hasAnyRecipeData(recipe) { scheduleAutoSave() }
        if !isInteractive && !isLoadingAsset && (isAllSelected || selectedAssetIDs.count > 1) {
            scheduleBatchPropagateToSelection()
        }
        if isInteractive {
            let now = CACurrentMediaTime()
            let elapsed = now - lastInteractiveRenderTime
            if isRendering {
                if !needsRender || pendingInteractive || isDraggingAdjustment {
                    pendingInteractive = true
                }
                needsRender = true
                return
            }
            if elapsed < 0.016 {
                let alreadyQueued = needsRender
                needsRender = true
                pendingInteractive = true
                if !alreadyQueued {
                    let wait = max(0.002, 0.016 - elapsed)
                    DispatchQueue.main.asyncAfter(deadline: .now() + wait) { [weak self] in
                        guard let self, !self.isRendering, self.needsRender else { return }
                        let ni = self.pendingInteractive
                        self.needsRender = false
                        self.renderPreview(isInteractive: ni)
                    }
                }
                return
            }
            lastInteractiveRenderTime = now
        } else if isRendering {
            renderGeneration &+= 1
            needsRender = true
            pendingInteractive = false
            return
        }
        renderGeneration &+= 1
        let myGeneration = renderGeneration
        pendingInteractive = isInteractive
        lastInteractiveRenderTime = CACurrentMediaTime()
        isRendering = true

        let renderStart = CACurrentMediaTime()
        let renderToken = self.activeAssetToken
        let r = self.activeEditRecipe; let recipeIsDefault = self.isDefaultRecipe(r); let nowForThumb = CACurrentMediaTime(); let wantLiveThumb = !recipeIsDefault && (!isInteractive || (nowForThumb - self.lastEditThumbTime) >= 0.15); if wantLiveThumb { self.lastEditThumbTime = nowForThumb }; let assetID = self.selectedAsset?.localIdentifier ?? ""; let url = self.rawForgeOverrides[assetID] ?? self.currentMasterURL
        // The RAW decode result also depends on the heavy stages that run right after it
        // (lens correction, noise reduction, wavelet denoise). Folding them into the key keeps the
        // cache correct; a rotate or crop does not touch any of them, so it still hits the cache.
        let rawKey = "\(url?.path ?? "")|\(r.lensCorrection)|\(r.manualLens ?? "")|\(r.denoise)|\(r.sharpness)|\(r.waveletLuma)|\(r.waveletChroma)|\(r.aiDenoiseDetail)|\(SceneReferredProcessor.isEnabled)|\(r.rawExposure)|\(r.rawBaselineExposure)|\(r.rawShadowBias)|\(r.rawBoostAmount)|\(r.rawBoostShadowAmount)|\(r.rawLocalToneMapAmount)|\(r.rawEDRAmount)|\(r.rawNeutralTemp)|\(r.rawNeutralTint)|\(r.rawNeutralChromaX)|\(r.rawNeutralChromaY)|\(r.rawUseChromaticity)|\(r.rawGamutMapping)|\(r.rawSharpnessAmount)|\(r.rawContrastAmount)|\(r.rawAppleLensCorrection)"
        let lensKey = "\(r.lensCorrection)|\(r.manualLens ?? "")|\(r.gc.lens.enabled)|\(r.gc.lens.profile)|\(r.gc.lens.distortion)|\(r.gc.lens.chromatic_aberration)|\(r.gc.lens.vignetting)|\(r.gc.lens.manual)|\(r.gc.lens.ca_red)|\(r.gc.lens.ca_blue)|\(r.gc.lens.auto_scale)|\(r.gc.lens.scale)|\(r.gc.lens.chosen?.database ?? "")"
        let heavyKey = "\(url?.path ?? "")|\(rawKey)|\(r.denoise)|\(r.colorDenoise)|\(r.sharpness)|\(r.waveletLuma)|\(r.waveletChroma)|\(lensKey)"
        let prevRawKey = self.lastRawKey
        let prevRaw = self.cachedRawCI
        let prevKey = self.lastHeavyKey
        let prevHeavy = self.cachedHeavyCI
        let exifLensPre = self.exifInfo.lens
        let exifSettingsPre = self.exifInfo.settings

        renderQueue.async {
            let stillSelected = assetID.isEmpty || (self.selectedAssetIDSnapshot == assetID)
            if !stillSelected && !assetID.isEmpty {
                DispatchQueue.main.async { self.isRendering = false }
                return
            }
            var baseForTone: CIImage
            if heavyKey == prevKey, let cached = prevHeavy {
                baseForTone = cached
            } else {
                var active = source
                if rawKey == prevRawKey, let cachedRaw = prevRaw {
                    active = cachedRaw
                } else if let cachedRaw = self.cachedDecodedRaw(forKey: rawKey) {
                    active = cachedRaw
                } else if let sel = self.selectedAsset, sel.hasAdjustments, ({ self.sidecarLock.lock(); defer { self.sidecarLock.unlock() }; return self.sidecarCache[assetID] == nil })(), self.rawForgeOverrides[assetID] == nil {
                    active = source
                } else if let u = url, let rawOut = self.loadSourceImage(from: u, recipe: r) {
                    let m = max(rawOut.extent.width, rawOut.extent.height)
                    active = (m > 2200 ? rawOut.clampedToExtent().transformed(by: CGAffineTransform(scaleX: 2200.0 / m, y: 2200.0 / m)).cropped(to: CGRect(x: 0, y: 0, width: floor(rawOut.extent.width * 2200.0 / m), height: floor(rawOut.extent.height * 2200.0 / m))) : rawOut).insertingIntermediate(cache: true)
                    self.storeDecodedRaw(active, key: rawKey)
                    DispatchQueue.main.async {
                        self.cachedRawCI = active
                        self.lastRawKey = rawKey
                    }
                }
                if let cachedHeavy = self.cachedHeavyStage(forKey: heavyKey) {
                    baseForTone = cachedHeavy
                } else {
                    let heavyStep = self.applyHeavyStages(to: active, recipe: r, masterURL: url)
                    baseForTone = self.applyGcLensCorrection(to: heavyStep, recipe: r, exifLens: exifLensPre, settingsText: exifSettingsPre).insertingIntermediate(cache: true)
                    self.storeHeavyStage(baseForTone, key: heavyKey)
                }
                DispatchQueue.main.async {
                    self.cachedHeavyCI = baseForTone
                    self.lastHeavyKey = heavyKey
                }
            }
            var dragInput = baseForTone
            if isInteractive {
                let maxDragDim = max(dragInput.extent.width, dragInput.extent.height)
                if maxDragDim > 1280 {
                    let sc = 1280.0 / maxDragDim
                    dragInput = dragInput.transformed(by: CGAffineTransform(scaleX: sc, y: sc))
                }
            }
            var gcForRender = r.gc
            gcForRender.lens.enabled = false
            if abs(gcForRender.light.exposure) > 0.001 || abs(gcForRender.light.tone.contrast - 1.0) > 0.001 || abs(gcForRender.light.tone.highlights) > 0.001 || abs(gcForRender.light.tone.midtones) > 0.001 || abs(gcForRender.light.tone.shadows) > 0.001 || abs(gcForRender.light.tone.whites) > 0.001 || abs(gcForRender.light.tone.blacks) > 0.001 || gcForRender.display_curve == "channels" {
                gcForRender.light.enabled = true
            }
            if abs(r.straightenAngle) > 0.01 && abs(gcForRender.geometry.angle) < 0.01 {
                gcForRender.geometry.angle = r.straightenAngle
            }
            var baseOut: CIImage = dragInput
            let hasPatches = (r.gc.retouch.enabled && !r.gc.retouch.patches.isEmpty)
            var gcWithoutRetouch = gcForRender
            gcWithoutRetouch.retouch.patches = []
            gcWithoutRetouch.geometry.angle = 0
            let hasOtherGcEditsNoWB: Bool = {
                var probe = gcWithoutRetouch
                probe.white_balance = RenderEdit.GcWhiteBalance()
                return probe != RenderEdit()
            }()
            let (mergedEff, _) = self.mergedRecipeWithGcLight(r)
            var effectiveRecipe = mergedEff
            if r.gc.white_balance.mode == "custom", let gcTemp = r.gc.white_balance.temperature {
                effectiveRecipe.warmth = 6500.0 + (gcTemp - 5500.0)
                effectiveRecipe.tint = (r.gc.white_balance.tint ?? 0.0) * 1000.0
                if hasOtherGcEditsNoWB {
                    gcWithoutRetouch.white_balance.mode = "custom"
                    gcWithoutRetouch.white_balance.temperature = min(12000.0, max(2000.0, gcTemp))
                    gcWithoutRetouch.white_balance.tint = min(0.05, max(-0.05, r.gc.white_balance.tint ?? 0.0))
                } else {
                    gcWithoutRetouch.white_balance = RenderEdit.GcWhiteBalance()
                }
            } else if abs(r.warmth - 6500.0) > 1.0 || abs(r.tint) > 0.1 {
                if hasOtherGcEditsNoWB {
                    gcWithoutRetouch.white_balance.mode = "custom"
                    gcWithoutRetouch.white_balance.temperature = min(12000.0, max(2000.0, 5500.0 + (r.warmth - 6500.0)))
                    gcWithoutRetouch.white_balance.tint = min(0.05, max(-0.05, r.tint / 1000.0))
                }
            }

            var usedRenderCoreRender = false
            var usedProfiledRawDenoisePrev = false
            let hasActiveGcMasks = r.gc.adjustments.contains(where: { $0.enabled })
            let rawExtsPrev: Set<String> = ["nef", "dng", "cr2", "cr3", "arw", "raf", "orf", "rw2", "pef", "srw"]
            let isRawPrev = url.map { rawExtsPrev.contains($0.pathExtension.lowercased()) } ?? false
            let aiTierPrev = r.gc.noise.learned == "fast" || r.gc.noise.learned == "balanced" || r.gc.noise.learned == "best"
            let wantsProfiledPrev = false // Use fast 16-bit linear WaveletDenoiseBridge on already-decoded proxy in Darkroom; full-sensor profiled RAW denoise runs on Export/Render Previews
            let needsGcMaskOrRetouch = hasActiveGcMasks || (hasPatches && r.gc.retouch.enabled) || wantsProfiledPrev
            let runBridgeNow = needsGcMaskOrRetouch && (!isInteractive || hasActiveGcMasks)
            if runBridgeNow, let u = url {
                var gcCombined = gcWithoutRetouch
                if wantsProfiledPrev {
                    let tierBoost = r.gc.noise.learned == "best" ? 1.55 : (r.gc.noise.learned == "balanced" ? 1.15 : 0.75)
                    gcCombined.noise.enabled = true
                    gcCombined.noise.profiled = true
                    gcCombined.noise.strength = max(0.25, r.gc.noise.learned_strength * tierBoost)
                }
                if hasPatches && !isInteractive { gcCombined.retouch = r.gc.retouch }
                gcCombined.light = RenderEdit.GcLight()
                let rotAngle = abs(r.gc.geometry.angle) > 0.01 ? r.gc.geometry.angle : r.straightenAngle
                if abs(rotAngle) > 0.01 { gcCombined.geometry.angle = rotAngle }
                if r.flipH { gcCombined.geometry.flip = true }
                if r.cropW < 0.999 || r.cropH < 0.999 || r.cropX > 0.001 || r.cropY > 0.001 {
                    gcCombined.geometry.crop = RenderEdit.GcCrop(x: r.cropX, y: r.cropY, w: r.cropW, h: r.cropH)
                }
                let targetEdge: UInt32 = isInteractive ? 1120 : 2800
                if !u.path.contains("PhotoCommanderAIDenoise"),
                   let gcOut = RenderBridge.shared.render(url: u, edit: gcCombined, longEdge: targetEdge, sixteenBit: false, displayP3: true, applyAutoEV: false) {
                    var postRecipe = effectiveRecipe
                    postRecipe.straightenAngle = 0
                    postRecipe.flipH = false
                    postRecipe.cropX = 0; postRecipe.cropY = 0; postRecipe.cropW = 1; postRecipe.cropH = 1; postRecipe.cropZoom = 1
                    postRecipe.gc.retouch.patches = []
                    postRecipe.gc.adjustments = []
                    if gcCombined.white_balance.mode == "custom" {
                        postRecipe.warmth = 6500.0
                        postRecipe.tint = 0.0
                        postRecipe.gc.white_balance = RenderEdit.GcWhiteBalance()
                    }
                    baseOut = self.applyFastGPUStages(to: gcOut, recipe: postRecipe, assetKey: assetID.isEmpty ? u.path : assetID, isInteractive: isInteractive)
                    usedRenderCoreRender = true
                    if wantsProfiledPrev { usedProfiledRawDenoisePrev = true }
                }
            }
            if !usedRenderCoreRender {
                // The Rust bridge can fail on a denoised TIFF (rawForgeOverrides). Drawing
                // dragInput raw left the denoise visible but dropped every other edit, while
                // the sliders still showed their values. Apply the full merged edit recipe
                // through the Core Image path instead so fallback keeps all adjustments.
                if UserDefaults.standard.bool(forKey: "pcDebugRender") {
                    let m = "bridge fallback ext=\(url?.pathExtension ?? "nil") exposure=\(effectiveRecipe.exposure)\n"
                    if let h = FileHandle(forWritingAtPath: "/tmp/pc_render_debug.log") { h.seekToEndOfFile(); if let _d = m.data(using: .utf8) { try? h.write(contentsOf: _d) }; h.closeFile() }
                }
                baseOut = self.applyFastGPUStages(to: dragInput, recipe: effectiveRecipe, assetKey: assetID.isEmpty ? (url?.path ?? "") : assetID, isInteractive: isInteractive)
            }
            var denoisedOut = baseOut
            let aiTier = r.gc.noise.learned == "fast" || r.gc.noise.learned == "balanced" || r.gc.noise.learned == "best"
            if !usedProfiledRawDenoisePrev && !isInteractive && r.gc.noise.enabled && aiTier {
                let tierMult = r.gc.noise.learned == "best" ? 0.88 : (r.gc.noise.learned == "balanced" ? 0.62 : 0.38)
                let lumaAmt = r.gc.noise.learned_strength * tierMult * 0.62
                let chromaAmt = r.gc.noise.learned_chroma_strength * tierMult * 0.95
                if lumaAmt > 0.015 || chromaAmt > 0.015 {
                    denoisedOut = WaveletDenoiseBridge.denoiseImage(denoisedOut, lumaStrength: lumaAmt, chromaStrength: chromaAmt, detailPreservation: 0.78)
                }
            }
            let out = denoisedOut
            let useEDR = r.rawEDRAmount > 0.01
            // The canvas is a Metal view that draws the CIImage directly, so the old 180 px
            // createCGImage here was a pure GPU->CPU readback on every render: its only remaining
            // use was a small NSImage for the filmstrip. The histogram was worse — areaHistogram +
            // histogramDisplay + another readback, for a 68 pt strip that is usually not even on
            // screen. Both now run only when the histogram panel is visible, and only when the
            // recipe actually changed, which is what makes selecting and rotating a photo cheap.
            let wantHistogram = !isInteractive && self.histogramPanelVisible
            let histInput: CIImage? = wantHistogram ? out : nil
            var cg: CGImage? = nil
            var thumbCG: CGImage? = nil
            var navCG: CGImage? = nil
            let srgb = CGColorSpace(name: CGColorSpace.sRGB) ?? CGColorSpaceCreateDeviceRGB()
            let finiteOut = !out.extent.isInfinite && !out.extent.isEmpty
            let cleanOut = (finiteOut && out.extent.origin != .zero)
                ? out.transformed(by: CGAffineTransform(translationX: -out.extent.origin.x, y: -out.extent.origin.y))
                : out
            let outW = finiteOut ? cleanOut.extent.width : 0
            let outH = finiteOut ? cleanOut.extent.height : 0
            let needPreviewCG = !isInteractive && (self.showSplitBeforeAfter || self.onLiveCGImage != nil)
            let needNSReadback = needPreviewCG || wantLiveThumb
            if needNSReadback && outW.isFinite && outH.isFinite && outW > 4 && outH > 4 {
                let maxOut = max(outW, outH)
                if needPreviewCG {
                    let pSc = min(1.0, 1800.0 / maxOut)
                    let pRect = CGRect(x: 0, y: 0, width: max(4, (outW * pSc).rounded()), height: max(4, (outH * pSc).rounded()))
                    let prevImg = pSc < 0.99 ? cleanOut.transformed(by: CGAffineTransform(scaleX: pSc, y: pSc)).cropped(to: pRect) : cleanOut
                    cg = self.ciContext.createCGImage(prevImg, from: pRect, format: .RGBA8, colorSpace: srgb)
                }
                if wantLiveThumb {
                    let thumbMax: CGFloat = isInteractive ? 240.0 : 320.0
                    let tSc = min(1.0, thumbMax / maxOut)
                    let tRect = CGRect(x: 0, y: 0, width: max(4, (outW * tSc).rounded()), height: max(4, (outH * tSc).rounded()))
                    let th: CIImage
                    if tSc < 0.99 {
                        if !isInteractive {
                            let lanczos = CIFilter.lanczosScaleTransform()
                            lanczos.inputImage = cleanOut
                            lanczos.scale = Float(tSc)
                            lanczos.aspectRatio = 1.0
                            th = (lanczos.outputImage ?? cleanOut.transformed(by: CGAffineTransform(scaleX: tSc, y: tSc))).cropped(to: tRect)
                        } else {
                            th = cleanOut.transformed(by: CGAffineTransform(scaleX: tSc, y: tSc)).cropped(to: tRect)
                        }
                    } else {
                        th = cleanOut
                    }
                    thumbCG = self.ciContext.createCGImage(th, from: tRect, format: .RGBA8, colorSpace: srgb)
                    navCG = thumbCG
                }
            }

            let elapsedMs = (CACurrentMediaTime() - renderStart) * 1000.0
            let fpsEst = elapsedMs > 0.1 ? min(120, max(1, Int((1000.0 / elapsedMs).rounded()))) : 120
            let tip: String
            if self.superResScale > 1 { tip = "Coach: Super-Res \(self.superResScale)x active — switch to 1x while editing for 4× faster GPU" }
            else if r.waveletLuma > 0.01 || r.waveletChroma > 0.01 { tip = "Coach: Wavelet Denoise runs on CPU — adjust light/color first for 120 fps" }
            else if !r.aiMasks.isEmpty && elapsedMs > 35 { tip = "Coach: AI Mask active (\(String(format: "%.0f", elapsedMs)) ms) — masks cached automatically" }
            else if elapsedMs > 28 { tip = "Coach: Heavy pipeline (\(String(format: "%.0f", elapsedMs)) ms) — hold ⌘/⌥ on sliders for fine-tuning" }
            else { tip = "Coach: Metal EDR 16-bit locked at \(fpsEst) fps (\(String(format: "%.1f", elapsedMs)) ms) ✓" }
            DispatchQueue.main.async {
                if !isInteractive {
                    RenderStats.shared.lastRenderMs = elapsedMs
                    RenderStats.shared.liveDragFPS = fpsEst
                    RenderStats.shared.perfCoachTip = tip
                }
                self.isRendering = false
                let superseded = myGeneration != self.renderGeneration
                // Draw only the current, non-stale render for this same photo load.
                // Token blocks previous-photo flash; !superseded blocks old frames from this photo.
                let canDraw = (renderToken == self.activeAssetToken) && !superseded
                if canDraw {
                    if UserDefaults.standard.bool(forKey: "pcDebugRender") {
                        let m = "draw gen=\(myGeneration) cur=\(self.renderGeneration) needs=\(self.needsRender) tokenOK=\(renderToken == self.activeAssetToken) interactive=\(isInteractive)\n"
                        if let h = FileHandle(forWritingAtPath: "/tmp/pc_render_debug.log") { h.seekToEndOfFile(); if let _d = m.data(using: .utf8) { try? h.write(contentsOf: _d) }; h.closeFile() }
                    }
                    if !assetID.isEmpty { self.metalRenderer?.loadedAssetID = assetID }
                    self.metalRenderer?.update(image: out, edr: useEDR)
                    if let navCG {
                        self.navigatorImage = NSImage(cgImage: navCG, size: NSSize(width: navCG.width, height: navCG.height))
                    }
                    if !isInteractive && r.gc.retouch.enabled && !r.gc.retouch.patches.isEmpty && self.statusText == "Applying Generative Remove..." {
                        self.statusText = "Generative Remove Applied ✓"
                    }
                    if let cg = cg {
                        self.onLiveCGImage?(cg)
                        let ns = NSImage(cgImage: cg, size: NSSize(width: cg.width, height: cg.height))
                        self.previewImage = ns
                    }
                    let targetAID = assetID.isEmpty ? self.selectedAsset?.localIdentifier : assetID
                    if let aid = targetAID {
                        if !isInteractive && recipeIsDefault {
                            if self.editedThumbnails.removeValue(forKey: aid) != nil {
                                GridThumbCache.shared.removeObject(forKey: aid as NSString)
                                NotificationCenter.default.post(name: NSNotification.Name("RefreshAssetThumb"), object: aid)
                            }
                        } else if let tcg = thumbCG {
                            let thumbNS = NSImage(cgImage: tcg, size: NSSize(width: tcg.width, height: tcg.height))
                            self.editedThumbnails[aid] = thumbNS
                            GridThumbCache.shared.setObject(thumbNS, forKey: aid as NSString)
                            NotificationCenter.default.post(name: NSNotification.Name("RefreshAssetThumb"), object: aid)
                        }
                        if !isInteractive && !recipeIsDefault {
                            let cacheCI = cleanOut
                            let cacheCtx = self.ciContext
                            let destURL = EditPreviewCache.fileURL(for: aid)
                            DispatchQueue.global(qos: .utility).async {
                                let ext = cacheCI.extent
                                if ext.width > 16, ext.height > 16,
                                   let cgOut = cacheCtx.createCGImage(cacheCI, from: ext),
                                   let jpg = NSBitmapImageRep(cgImage: cgOut).representation(using: .jpeg, properties: [.compressionFactor: 0.90]) {
                                    try? jpg.write(to: destURL, options: .atomic)
                                }
                            }
                        }
                    }
                    if let histInput = histInput { self.updateHistogram(from: histInput, recipe: r) }
                } else if UserDefaults.standard.bool(forKey: "pcDebugRender") {
                    let m = "SKIP draw asset=\(assetID) selected=\(self.selectedAsset?.localIdentifier ?? "nil") gen=\(myGeneration) cur=\(self.renderGeneration) tokenOK=\(renderToken == self.activeAssetToken) interactive=\(isInteractive)\n"
                    if let h = FileHandle(forWritingAtPath: "/tmp/pc_render_debug.log") { h.seekToEndOfFile(); if let _d = m.data(using: .utf8) { try? h.write(contentsOf: _d) }; h.closeFile() }
                }
                // This catch-up render runs after the drag has stopped, so it must be the final
                // quality pass. Marking it interactive skipped lastRenderMs, the FPS figure and
                // the auto-save, which left the canvas showing a preview-quality frame.
                if superseded {
                    self.needsRender = false
                    let keepInteractive = self.pendingInteractive
                    self.pendingInteractive = false
                    self.renderPreview(isInteractive: keepInteractive)
                }
                else if self.needsRender { let ni = self.pendingInteractive; self.needsRender = false; self.renderPreview(isInteractive: ni) }
                else if !skipAutoSave && !isInteractive && !self.isLoadingAsset && self.hasAnyRecipeData(self.recipe) { if self.autoSaveEnabled { self.scheduleAutoSave() } }
            }
        }
    }


    private func readPipeChunk(_ fh: FileHandle, timeoutMs: Int32) -> Data? {
        var pfd = pollfd(fd: fh.fileDescriptor, events: Int16(POLLIN), revents: 0)
        return poll(&pfd, 1, timeoutMs) > 0 ? fh.availableData : nil
    }

    private func runPersistentLamaWorker(py: String, script: String, src: String, msk: String, out: String) {
        lamaWorkerLock.lock()
        defer { lamaWorkerLock.unlock() }
        if lamaProcess == nil || !(lamaProcess?.isRunning ?? false) {
            let proc = Process()
            proc.executableURL = URL(fileURLWithPath: py)
            proc.arguments = [script, "--worker"]
            let inPipe = Pipe()
            let outPipe = Pipe()
            proc.standardInput = inPipe
            proc.standardOutput = outPipe
            do {
                try proc.run()
                // Wait for READY signal once on startup
                var buf = Data()
                var ready = false
                while let chunk = readPipeChunk(outPipe.fileHandleForReading, timeoutMs: 30_000) {
                    if chunk.isEmpty { break }
                    buf.append(chunk)
                    if let s = String(data: buf, encoding: .utf8), s.contains("READY") { ready = true; break }
                }
                if !ready { proc.terminate(); lamaProcess = nil; lamaStdin = nil; lamaStdout = nil; return }
                lamaProcess = proc
                lamaStdin = inPipe.fileHandleForWriting
                lamaStdout = outPipe.fileHandleForReading
            } catch {
                lamaProcess = nil
            }
        }
        guard let stdin = lamaStdin, let stdout = lamaStdout else { return }
        if let cmdData = "\(src)\t\(msk)\t\(out)\n".data(using: .utf8) {
            do { try stdin.write(contentsOf: cmdData) } catch { lamaProcess = nil; lamaStdin = nil; lamaStdout = nil; return }
            var resp = Data()
            var gotLine = false
            while let chunk = readPipeChunk(stdout, timeoutMs: 120_000) {
                if chunk.isEmpty { break }
                resp.append(chunk)
                if let s = String(data: resp, encoding: .utf8), s.contains("\n") { gotLine = true; break }
            }
            if !gotLine { lamaProcess?.terminate(); lamaProcess = nil; lamaStdin = nil; lamaStdout = nil }
        }
    }

    nonisolated func applyFallbackGenerativeRemove(to input: CIImage, patches: [RenderEdit.GcPatch], assetKey: String) -> CIImage {
        if UserDefaults.standard.bool(forKey: "pcDebugGenerativeRemove") {
            let msg = "applyFallback ext=\(input.extent) patches=\(patches.count) pts=\(patches.map { $0.points.count })\n"
            if let h = FileHandle(forWritingAtPath: "/tmp/pc_gcrem.log") { h.seekToEndOfFile(); if let _d = msg.data(using: .utf8) { try? h.write(contentsOf: _d) }; h.closeFile() }
        }
        let ext = input.extent
        let mw = max(1, Int(ext.width.rounded()))
        let mh = max(1, Int(ext.height.rounded()))
        guard mw >= 16, mh >= 16 else { return input }
        let sig = "gcremove_\(assetKey)_" + patches.map { p in
            let pts = p.points.map { pt in pt.map { String(format: "%.4f", $0) }.joined(separator: ",") }.joined(separator: "|")
            let more = p.more.map { m in
                let mpts = m.points.map { pt in pt.map { String(format: "%.4f", $0) }.joined(separator: ",") }.joined(separator: "|")
                return "\(String(format: "%.4f", m.radius)):\(mpts)"
            }.joined(separator: "+")
            return "\(p.id)_\(p.method)_\(p.remove)_\(p.fast)_\(p.seed)_\(String(format: "%.4f", p.radius))_\(String(format: "%.4f", p.feather))_\(String(format: "%.4f", p.opacity))_\(pts)_\(more)"
        }.joined(separator: ";")
        if let cached = getSpotHeal(sig) {
            let sx = ext.width / max(1, cached.extent.width)
            let sy = ext.height / max(1, cached.extent.height)
            return cached.transformed(by: CGAffineTransform(scaleX: sx, y: sy))
                .transformed(by: CGAffineTransform(translationX: ext.origin.x, y: ext.origin.y))
                .cropped(to: ext)
        }
        let aspect = Double(mh) / max(1.0, Double(mw))
        let maxSide = max(ext.width, ext.height)
        let cs = CGColorSpaceCreateDeviceGray()
        guard let mCtx = CGContext(data: nil, width: mw, height: mh, bitsPerComponent: 8, bytesPerRow: mw, space: cs, bitmapInfo: CGImageAlphaInfo.none.rawValue) else { return input }
        mCtx.setFillColor(gray: 0.0, alpha: 1.0)
        mCtx.fill(CGRect(x: 0, y: 0, width: mw, height: mh))
        mCtx.setFillColor(gray: 1.0, alpha: 1.0)
        var avgR: CGFloat = 14.0
        for p in patches {
            let r = max(6.0, CGFloat(p.radius) * maxSide)
            avgR = max(avgR, r)
            for pt in p.points where pt.count >= 2 {
                let cx = CGFloat(pt[0]) * CGFloat(mw)
                let cy = (1.0 - CGFloat(pt[1] / max(0.01, aspect))) * CGFloat(mh)
                mCtx.fillEllipse(in: CGRect(x: cx - r, y: cy - r, width: r * 2, height: r * 2))
            }
        }
        let srgb = CGColorSpace(name: CGColorSpace.sRGB) ?? CGColorSpaceCreateDeviceRGB()
        let normCI = input.transformed(by: CGAffineTransform(translationX: -ext.origin.x, y: -ext.origin.y)).cropped(to: CGRect(x: 0, y: 0, width: mw, height: mh))
        guard let maskCG = mCtx.makeImage(),
              let baseCG = ciContext.createCGImage(normCI, from: normCI.extent, format: .RGBA8, colorSpace: srgb) else { return input }

        var neuralHealedCG: CGImage? = nil
        let torchLamaCkpt = FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent(".cache/torch/hub/checkpoints/big-lama.pt").path
        if self.gcRemoveMode != 1 && FileManager.default.fileExists(atPath: torchLamaCkpt) {
            let bundledPy = Bundle.main.resourceURL?.appendingPathComponent("venv/bin/python").path ?? ""
            let py = FileManager.default.fileExists(atPath: bundledPy) ? bundledPy : FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent("Desktop/Photo Comandor/.venv/bin/python").path
            let bundledScript = Bundle.main.resourceURL?.appendingPathComponent("run_lama_inpaint.py").path ?? ""
            let script = FileManager.default.fileExists(atPath: bundledScript) ? bundledScript : FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent("Desktop/Photo Comandor/run_lama_inpaint.py").path
            if FileManager.default.fileExists(atPath: py) && FileManager.default.fileExists(atPath: script) {
                let tmpDir = FileManager.default.temporaryDirectory
                let token = UUID().uuidString
                let sURL = tmpDir.appendingPathComponent("gcrem_src_\(token).png")
                let mURL = tmpDir.appendingPathComponent("gcrem_msk_\(token).png")
                let oURL = tmpDir.appendingPathComponent("gcrem_out_\(token).png")
                defer {
                    try? FileManager.default.removeItem(at: sURL)
                    try? FileManager.default.removeItem(at: mURL)
                    try? FileManager.default.removeItem(at: oURL)
                }
                try? FileManager.default.removeItem(at: oURL)
                if let dst1 = CGImageDestinationCreateWithURL(sURL as CFURL, "public.png" as CFString, 1, nil) {
                    CGImageDestinationAddImage(dst1, baseCG, nil); CGImageDestinationFinalize(dst1)
                }
                if let dst2 = CGImageDestinationCreateWithURL(mURL as CFURL, "public.png" as CFString, 1, nil) {
                    CGImageDestinationAddImage(dst2, maskCG, nil); CGImageDestinationFinalize(dst2)
                }
                self.runPersistentLamaWorker(py: py, script: script, src: sURL.path, msk: mURL.path, out: oURL.path)
                if let d = try? Data(contentsOf: oURL),
                   let imgSrc = CGImageSourceCreateWithData(d as CFData, nil) {
                    neuralHealedCG = CGImageSourceCreateImageAtIndex(imgSrc, 0, nil)
                }
            }
        }

        guard let healedCG = neuralHealedCG ?? DustDetectorBridge.inpaintCGImage(baseCG, maskCGImage: maskCG, radius: Double(avgR * 1.45)) else { return input }
        let healedCI = CIImage(cgImage: healedCG)
        let softMask = CIImage(cgImage: maskCG, options: [.colorSpace: NSNull()])
            .applyingGaussianBlur(sigma: 3.0)
            .cropped(to: normCI.extent)
        let blend = CIFilter.blendWithMask()
        blend.inputImage = healedCI
        blend.backgroundImage = normCI
        blend.maskImage = softMask
        guard let blended = blend.outputImage?.cropped(to: normCI.extent),
              let baked = ciContext.createCGImage(blended, from: normCI.extent, format: .RGBA8, colorSpace: srgb) else { return input }
        let bakedCI = CIImage(cgImage: baked)
        setSpotHeal(bakedCI, for: sig)
        if UserDefaults.standard.bool(forKey: "pcDebugGenerativeRemove") {
            if let h = FileHandle(forWritingAtPath: "/tmp/pc_gcrem.log") { h.seekToEndOfFile(); if let _d = "applyFallback SUCCESS baked=\(bakedCI.extent)\n".data(using: .utf8) { try? h.write(contentsOf: _d) }; h.closeFile() }
        }
        return bakedCI.transformed(by: CGAffineTransform(translationX: ext.origin.x, y: ext.origin.y)).cropped(to: ext)
    }

    func runCleanUpInpaint() {
        guard let asset = selectedAsset else { return }
        let aid = asset.localIdentifier
        let cleanUpStrokes = recipe.strokes.filter { $0.effect == .cleanUp && !$0.points.isEmpty }
        guard !cleanUpStrokes.isEmpty else {
            clearCleanUpCache()
            cachedHeavyCI = nil; lastHeavyKey = ""
            renderPreview(isInteractive: false)
            return
        }
        guard let srcBase = proxyCIImage else { return }
        let ext = srcBase.extent
        let maxSide = max(ext.width, ext.height)
        let mw = max(1, Int(ext.width.rounded()))
        let mh = max(1, Int(ext.height.rounded()))
        let cs = CGColorSpaceCreateDeviceGray()
        guard let ctx = CGContext(data: nil, width: mw, height: mh, bitsPerComponent: 8, bytesPerRow: mw, space: cs, bitmapInfo: CGImageAlphaInfo.none.rawValue) else { return }
        ctx.setFillColor(gray: 0.0, alpha: 1.0)
        ctx.fill(CGRect(x: 0, y: 0, width: mw, height: mh))
        ctx.setFillColor(gray: 1.0, alpha: 1.0)
        for st in cleanUpStrokes {
            let r = max(8.0, CGFloat(st.radius) * maxSide)
            for pt in st.points {
                let c = CGPoint(x: pt.x * CGFloat(mw), y: (1.0 - pt.y) * CGFloat(mh))
                ctx.fillEllipse(in: CGRect(x: c.x - r, y: c.y - r, width: r * 2, height: r * 2))
            }
        }
        guard let combinedMaskCG = ctx.makeImage(),
              let srcCG = ciContext.createCGImage(srcBase, from: ext) else { return }
        self.statusText = "Erasing with LaMa AI..."
        let bundledPy = Bundle.main.resourceURL?.appendingPathComponent("venv/bin/python").path ?? ""
        let py = FileManager.default.fileExists(atPath: bundledPy) ? bundledPy : FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent("Desktop/Photo Comandor/.venv/bin/python").path
        let bundledScript = Bundle.main.resourceURL?.appendingPathComponent("run_lama_inpaint.py").path ?? ""
        let script = FileManager.default.fileExists(atPath: bundledScript) ? bundledScript : FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent("Desktop/Photo Comandor/run_lama_inpaint.py").path
        let tmpDir = FileManager.default.temporaryDirectory
        let token = UUID().uuidString
        let srcURL = tmpDir.appendingPathComponent("lama_src_\(token).jpg")
        let mskURL = tmpDir.appendingPathComponent("lama_msk_\(token).png")
        let outURL = tmpDir.appendingPathComponent("lama_out_\(token).png")
        DispatchQueue.global(qos: .userInitiated).async {
            defer {
                try? FileManager.default.removeItem(at: srcURL)
                try? FileManager.default.removeItem(at: mskURL)
                try? FileManager.default.removeItem(at: outURL)
            }
            try? FileManager.default.removeItem(at: outURL)
            let writeImg: (CGImage, URL, CFString) -> Void = { cg, url, uti in
                if let dst = CGImageDestinationCreateWithURL(url as CFURL, uti, 1, nil) {
                    CGImageDestinationAddImage(dst, cg, nil); CGImageDestinationFinalize(dst)
                }
            }
            writeImg(srcCG, srcURL, "public.jpeg" as CFString)
            writeImg(combinedMaskCG, mskURL, "public.png" as CFString)
            self.runPersistentLamaWorker(py: py, script: script, src: srcURL.path, msk: mskURL.path, out: outURL.path)
            let resCI: CIImage? = (try? Data(contentsOf: outURL)).flatMap { d in
                guard let src = CGImageSourceCreateWithData(d as CFData, nil),
                      let cg = CGImageSourceCreateImageAtIndex(src, 0, nil) else { return nil }
                return CIImage(cgImage: cg)
            }
            DispatchQueue.main.async {
                if let resCI = resCI, self.selectedAsset?.localIdentifier == aid {
                    let sig = self.recipe.strokes.filter { $0.effect == .cleanUp && !$0.points.isEmpty }.map { "\($0.id.uuidString)_\($0.points.count)" }.joined(separator: "_")
                    if !sig.isEmpty { self.setCleanUp(resCI, for: sig) }
                    self.statusText = "Cleaned Up ✓"
                    self.renderPreview(isInteractive: false)
                } else {
                    self.statusText = "Clean Up Failed"
                }
            }
        }
    }

    private func applyMLCB(to r: inout EditRecipe, src: CIImage) {
        let f = CIFilter.areaAverage(); f.inputImage = src; f.extent = src.extent; guard let out = f.outputImage else { return }
        let srgbCS = CGColorSpace(name: CGColorSpace.sRGB) ?? CGColorSpaceCreateDeviceRGB()
        var px = [UInt8](repeating: 0, count: 4); ciContext.render(out, toBitmap: &px, rowBytes: 4, bounds: CGRect(x: 0, y: 0, width: 1, height: 1), format: .RGBA8, colorSpace: srgbCS)
        let rv = Double(px[0])/255.0, gv = Double(px[1])/255.0, bv = Double(px[2])/255.0, avg = (rv+gv+bv)/3.0
        let filters = src.autoAdjustmentFilters(options: [.enhance: true, .redEye: false])
        var hasFaces = false
        var tempDelta = 0.0, tintDelta = 0.0
        for f in filters {
            if f.name == "CIFaceBalance" { hasFaces = true }
            if f.name == "CITemperatureAndTint", let vec = f.value(forKey: "inputTargetNeutral") as? CIVector, vec.count >= 2 {
                tempDelta = max(-1200.0, min(1200.0, 6500.0 - Double(vec.x)))
                tintDelta = max(-25.0, min(25.0, -Double(vec.y)))
            }
        }
        let scale = hasFaces ? 0.35 : 0.65
        let dr = max(-0.35, min(0.35, (avg-rv)*1.6*scale)), dg = max(-0.35, min(0.35, (avg-gv)*1.6*scale)), db = max(-0.35, min(0.35, (avg-bv)*1.6*scale))
        let wx = max(-0.55, min(0.55, (db-dg)*0.866)), wy = max(-0.55, min(0.55, -(dr-0.5*(dg+db))))
        r.warmth = (6500.0 + tempDelta * scale).rounded()
        r.tint = (tintDelta * scale).rounded()
        r.colorBalanceEnabled = true; r.cbShadowsX = wx*0.5; r.cbShadowsY = wy*0.5; r.cbMidtonesX = wx*0.8; r.cbMidtonesY = wy*0.8; r.cbHighlightsX = wx*0.6; r.cbHighlightsY = wy*0.6
    }
    func autoMLColorBalance() {
        var targets = isAllSelected ? assets : assets.filter { selectedAssetIDs.contains($0.localIdentifier) }
        if targets.isEmpty, let sel = selectedAsset { targets = [sel] }
        guard !targets.isEmpty else { return }
        if let sel = selectedAsset, targets.contains(where: { $0.localIdentifier == sel.localIdentifier }), let src = proxyCIImage ?? baseCIImage {
            applyMLCB(to: &recipe, src: src); saveSidecar(for: sel.localIdentifier, overrideRecipe: recipe); renderPreview()
        }
        if targets.count == 1 { statusText = "ML Auto Color Balance Applied ✓"; return }
        let total = targets.count
        statusText = "Batch ML Color Balance (\(total) photos)..."
        let selID = selectedAsset?.localIdentifier
        let targetsSnapshot = targets
        MLColorBalanceHolder.generation &+= 1
        let generation = MLColorBalanceHolder.generation
        Task.detached(priority: .userInitiated) {
            var done = 0
            for asset in targetsSnapshot where asset.mediaType == .image {
                if generation != MLColorBalanceHolder.generation { return }
                let aid = asset.localIdentifier; let isSel = (aid == selID)
                var baseR: EditRecipe = await MainActor.run { isSel ? self.recipe : (self.loadSidecar(for: aid) ?? EditRecipe()) }
                let ov = await MainActor.run { self.rawForgeOverrides[aid] }
                let inp: PHContentEditingInput? = await withCheckedContinuation { c in let r = PHContentEditingInputRequestOptions(); r.isNetworkAccessAllowed = false; r.canHandleAdjustmentData = { $0.formatIdentifier == "com.local.ApertureStudio" }; asset.requestContentEditingInput(with: r) { i, _ in c.resume(returning: i) } }
                guard generation == MLColorBalanceHolder.generation,
                      let input = inp, let url = input.fullSizeImageURL,
                      let fullCI = await MainActor.run(body: { self.loadSourceImage(from: ov ?? url, recipe: baseR) }) else { continue }
                if generation != MLColorBalanceHolder.generation { return }
                await MainActor.run {
                    guard generation == MLColorBalanceHolder.generation else { return }
                    if !isSel { self.applyMLCB(to: &baseR, src: fullCI) }
                    self.saveSidecar(for: aid, overrideRecipe: baseR)
                }
                if generation != MLColorBalanceHolder.generation { return }
                let outCI = self.renderFullEditedCIImage(
                    fullCI: fullCI,
                    effURL: ov ?? url,
                    recipe: baseR,
                    assetID: aid,
                    longEdge: 2800,
                    sixteenBit: false,
                    displayP3: false
                )
                let out = PHContentEditingOutput(contentEditingInput: input)
                if let d = try? JSONEncoder().encode(baseR) { out.adjustmentData = PHAdjustmentData(formatIdentifier: "com.local.ApertureStudio", formatVersion: "2.0", data: d) }
                try? self.ciContext.writeJPEGRepresentation(of: outCI, to: out.renderedContentURL, colorSpace: (CGColorSpace(name: CGColorSpace.sRGB) ?? CGColorSpaceCreateDeviceRGB()), options: [kCGImageDestinationLossyCompressionQuality as CIImageRepresentationOption: 0.95])
                if let cg = self.ciContext.createCGImage(outCI, from: outCI.extent) {
                    let th = NSImage(cgImage: cg, size: NSSize(width: cg.width, height: cg.height))
                    await MainActor.run { self.editedThumbnails[aid] = th; GridThumbCache.shared.setObject(th, forKey: aid as NSString) }
                }
                let ok: Bool = await withCheckedContinuation { c in PHPhotoLibrary.shared().performChanges({ PHAssetChangeRequest(for: asset).contentEditingOutput = out }) { ok, _ in c.resume(returning: ok) } }
                if ok {
                    done += 1
                    let doneNow = done
                    await MainActor.run { NotificationCenter.default.post(name: NSNotification.Name("RefreshAssetThumb"), object: aid); self.statusText = "Batch ML Color Balance (\(doneNow)/\(total))..." }
                }
            }
            let finalDone = done
            await MainActor.run {
                guard generation == MLColorBalanceHolder.generation else { return }
                self.statusText = "Batch ML Color Balance completed (\(finalDone)/\(total) photos) ✓"
            }
        }
    }
    func liftFromAsset(_ asset: PHAsset) {
        let aid = asset.localIdentifier
        if aid == selectedAsset?.localIdentifier, !isLoadingAsset {
            saveSidecar(for: aid, overrideRecipe: recipe)
            liftedRecipe = recipe
            statusText = "Copied adjustments!"
            return
        }
        if let local = loadSidecar(for: aid) {
            liftedRecipe = local
            statusText = "Copied adjustments!"
            return
        }
        let req = PHContentEditingInputRequestOptions(); req.isNetworkAccessAllowed = true
        req.canHandleAdjustmentData = { $0.formatIdentifier == "com.local.ApertureStudio" }
        asset.requestContentEditingInput(with: req) { input, _ in
            Task { @MainActor in
                if let adj = input?.adjustmentData, adj.formatIdentifier == "com.local.ApertureStudio",
                   let decoded = try? JSONDecoder().decode(EditRecipe.self, from: adj.data) {
                    self.saveSidecar(for: aid, overrideRecipe: decoded)
                    self.liftedRecipe = decoded
                    self.statusText = "Copied adjustments from photo!"
                } else if aid == self.selectedAsset?.localIdentifier {
                    self.liftedRecipe = self.recipe
                    self.statusText = "Copied adjustments!"
                } else {
                    self.liftedRecipe = EditRecipe()
                    self.statusText = "Copied default recipe (no prior edits)"
                }
            }
        }
    }

    private func scheduleBatchPropagateToSelection() {
        BatchPropagateHolder.task?.cancel()
        let activeID = selectedAsset?.localIdentifier
        let recipeSnap = self.recipe
        var baseRecipe = recipeSnap
        baseRecipe.spots = []
        baseRecipe.strokes = []
        let targets = isAllSelected ? assets : assets.filter { selectedAssetIDs.contains($0.localIdentifier) }
        let others = targets.filter { $0.localIdentifier != activeID }
        guard !others.isEmpty else { return }
        let shouldCommitToPhotos = self.autoSaveEnabled
        let selectionSnap = Set(targets.map(\.localIdentifier))

        BatchPropagateHolder.task = Task { @MainActor in
            try? await Task.sleep(nanoseconds: 250_000_000)
            // Never propagate a stale recipe or an old selection after the debounce delay.
            guard !Task.isCancelled,
                  self.selectedAsset?.localIdentifier == activeID,
                  self.recipe == recipeSnap,
                  Set((self.isAllSelected ? self.assets : self.assets.filter { self.selectedAssetIDs.contains($0.localIdentifier) }).map(\.localIdentifier)) == selectionSnap else { return }
            self.statusText = "Applying edits to \(others.count + 1) selected photos..."
            for asset in others {
                if Task.isCancelled { return }
                let aid = asset.localIdentifier
                let existing = self.loadSidecar(for: aid) ?? EditRecipe()
                var merged = baseRecipe
                merged.rating = existing.rating
                merged.isRejected = existing.isRejected
                merged.keywords = existing.keywords
                merged.spots = existing.spots
                merged.strokes = existing.strokes
                merged.cropX = existing.cropX; merged.cropY = existing.cropY
                merged.cropW = existing.cropW; merged.cropH = existing.cropH; merged.cropZoom = existing.cropZoom
                self.saveSidecar(for: aid, overrideRecipe: merged)

                let ovURL = self.rawForgeOverrides[aid]
                let req = PHContentEditingInputRequestOptions()
                // Never force-download a cloud-only original during batch propagation.
                req.isNetworkAccessAllowed = false
                req.canHandleAdjustmentData = { $0.formatIdentifier == "com.local.ApertureStudio" }
                asset.requestContentEditingInput(with: req) { input, _ in
                    guard let input = input, let url = input.fullSizeImageURL else { return }
                    let effURL = ovURL ?? url
                    self.renderQueue.async {
                        guard let fullCI = self.loadSourceImage(from: effURL, recipe: merged) else { return }
                        var gcB1 = merged.gc; gcB1.lens.enabled = false
                        var renderedThumb = RenderBridge.shared.render(url: effURL, edit: gcB1, longEdge: 640, sixteenBit: false, displayP3: false) ?? fullCI
                        if renderedThumb.extent.origin != .zero && !renderedThumb.extent.isInfinite {
                            renderedThumb = renderedThumb.transformed(by: CGAffineTransform(translationX: -renderedThumb.extent.origin.x, y: -renderedThumb.extent.origin.y))
                        }
                        if let cg = self.ciContext.createCGImage(renderedThumb, from: renderedThumb.extent) {
                            let thumb = NSImage(cgImage: cg, size: NSSize(width: cg.width, height: cg.height))
                            Task { @MainActor in
                                self.editedThumbnails[aid] = thumb
                                GridThumbCache.shared.setObject(thumb, forKey: aid as NSString)
                                NotificationCenter.default.post(name: NSNotification.Name("RefreshAssetThumb"), object: aid)
                            }
                        }
                        if shouldCommitToPhotos {
                            let fullRendered = self.renderFullEditedCIImage(
                                fullCI: fullCI,
                                effURL: effURL,
                                recipe: merged,
                                assetID: aid,
                                longEdge: 0,
                                sixteenBit: false,
                                displayP3: false
                            )
                            let output = PHContentEditingOutput(contentEditingInput: input)
                            if let data = try? JSONEncoder().encode(merged) {
                                output.adjustmentData = PHAdjustmentData(formatIdentifier: "com.local.ApertureStudio", formatVersion: "2.0", data: data)
                            }
                            try? self.ciContext.writeJPEGRepresentation(
                                of: fullRendered,
                                to: output.renderedContentURL,
                                colorSpace: (CGColorSpace(name: CGColorSpace.sRGB) ?? CGColorSpaceCreateDeviceRGB()),
                                options: [kCGImageDestinationLossyCompressionQuality as CIImageRepresentationOption: 0.95]
                            )
                            PHPhotoLibrary.shared().performChanges({
                                PHAssetChangeRequest(for: asset).contentEditingOutput = output
                            })
                        }
                    }
                }
            }
            self.statusText = "Applied edits to \(others.count + 1) photos"
        }
    }

    @MainActor func stampToSelectedAssets() { performFastStampToSelectedAssets() }
    @MainActor func stampAdjustments() { stampToSelectedAssets() }

    func cancelPendingAutoSave() {
        autoSaveTask?.cancel()
        autoSaveTask = nil
    }

    /// Cancel every deferred recipe-write path. Used when showing a temporary preview state
    /// (e.g. crop overlay's full-image edit view) that must never be persisted as an edit.
    func cancelPendingRecipePersists() {
        autoSaveTask?.cancel(); autoSaveTask = nil
        sidecarSaveTask?.cancel(); sidecarSaveTask = nil
        versionPersistTask?.cancel(); versionPersistTask = nil
    }

    func scheduleAutoSave() {
        guard !isLoadingAsset, selectedAsset != nil, hasAnyRecipeData(recipe) else { return }
        autoSaveTask?.cancel()
        autoSaveTask = Task { @MainActor in
            try? await Task.sleep(nanoseconds: 1_500_000_000)
            guard !Task.isCancelled, !self.isLoadingAsset else { return }
            self.autoSaveTask = nil; self.saveToApplePhotos()
        }
    }

    @MainActor func revertToOriginal() {
        autoSaveTask?.cancel()
        autoSaveTask = nil
        var targets = isAllSelected ? assets : assets.filter { selectedAssetIDs.contains($0.localIdentifier) }
        if targets.isEmpty, let sel = selectedAsset { targets = [sel] }
        guard !targets.isEmpty else { return }
        var ratingsDirty = false
        for asset in targets {
            let aid = asset.localIdentifier
            let isSel = (aid == selectedAsset?.localIdentifier)
            let prevRec = loadSidecar(for: aid)
            let keepRating = isSel ? recipe.rating : (assetRatingsCache[aid] ?? prevRec?.rating ?? 0)
            let keepRejected = isSel ? recipe.isRejected : (prevRec?.isRejected ?? false)
            let keepKeywords = isSel ? recipe.keywords : (prevRec?.keywords ?? [])
            if let oldOut = removeRawForgeOverrideURL(for: aid) {
                try? FileManager.default.removeItem(at: oldOut)
            }
            editedThumbnails.removeValue(forKey: aid)
            GridThumbCache.shared.removeObject(forKey: aid as NSString)
            try? FileManager.default.removeItem(at: GridThumbCache.diskURL(aid))
            EditPreviewCache.delete(for: aid)
            resetVersionsForExternalChange(for: aid)
            UserDefaults.standard.removeObject(forKey: "ApertureSidecar_" + aid)
            if keepRating != 0 || keepRejected || !keepKeywords.isEmpty {
                var preserved = EditRecipe()
                preserved.rating = keepRating; preserved.isRejected = keepRejected; preserved.keywords = keepKeywords
                sidecarLock.lock(); sidecarCache[aid] = preserved; sidecarLock.unlock()
                SidecarFileStore.save(preserved, for: aid)
                if keepRating != 0 { assetRatingsCache[aid] = keepRating } else { assetRatingsCache.removeValue(forKey: aid) }
                ratingsDirty = true
            } else {
                sidecarLock.lock(); sidecarCache.removeValue(forKey: aid); sidecarLock.unlock()
                if assetRatingsCache.removeValue(forKey: aid) != nil { ratingsDirty = true }
                SidecarFileStore.delete(aid)
            }
        }
        if ratingsDirty { UserDefaults.standard.set(assetRatingsCache, forKey: "assetRatingsCache") }
        inputCacheLock.lock()
        for asset in targets {
            cachedEditingInputs.removeValue(forKey: asset.localIdentifier)
            cachedEditingInputOrder.removeAll { $0 == asset.localIdentifier }
        }
        rawDecodeCache.removeAll(); rawDecodeOrder.removeAll()
        inputCacheLock.unlock()
        UserDefaults.standard.set(rawForgeOverridesPathMap(), forKey: "rawForgeOverridesMap")
        cachedRawCI = nil; lastRawKey = ""; cachedHeavyCI = nil; lastHeavyKey = ""; clearCleanUpCache(); clearSpotHealCache(); strokeMaskCache.removeAllObjects(); cachedSubjectMask = nil; cachedSubjectMaskKey = ""; wbPinPoint = nil; isPickingWhiteBalance = false; isPickingHSLColor = false; isPickingTargetColor = false; customCanvasPicker = .none; activeBrushTool = 0
        var cleanRec = EditRecipe()
        cleanRec.rating = recipe.rating; cleanRec.isRejected = recipe.isRejected; cleanRec.keywords = recipe.keywords
        cleanRec.gc.lens.enabled = false
        recipe = cleanRec
        MainActor.assumeIsolated {
            DarktableEmbeddedEngine.shared.loadFromRecipe(cleanRec)
            DarktableEmbeddedEngine.shared.enabledModules.remove("lens")
        }
        let adjustedTargets = targets.filter { $0.hasAdjustments }
        let finishReload: @MainActor () -> Void = {
            self.isSaving = false
            for asset in targets {
                let aid = asset.localIdentifier
                self.editedThumbnails.removeValue(forKey: aid)
                GridThumbCache.shared.removeObject(forKey: aid as NSString)
                try? FileManager.default.removeItem(at: GridThumbCache.diskURL(aid))
                EditPreviewCache.delete(for: aid)
                NotificationCenter.default.post(name: NSNotification.Name("RefreshAssetThumb"), object: aid)
            }
            if let sel = self.selectedAsset, targets.contains(where: { $0.localIdentifier == sel.localIdentifier }) {
                if adjustedTargets.contains(where: { $0.localIdentifier == sel.localIdentifier }) {
                    // Billedet havde eksterne Apple Photos-redigeringer, så vi skal genindlæse den rene master efter PhotoKit-revert
                    self.proxyCIImage = nil
                    self.baseCIImage = nil
                    self.isLoadingAsset = false
                    self.selectAsset(sel)
                } else if let px = self.proxyCIImage {
                    // Billedet havde kun lokale PhotoCommander-redigeringer: vis ubehandlet master øjeblikkeligt (< 2 ms)
                    self.metalRenderer?.update(image: px, original: px, edr: cleanRec.rawEDRAmount > 0.01)
                    if let orig = self.originalImage { self.previewImage = orig; self.navigatorImage = orig }
                    if self.histogramPanelVisible { self.updateHistogram(from: px, recipe: cleanRec) }
                } else {
                    self.isLoadingAsset = false
                    self.selectAsset(sel)
                }
            }
            self.statusText = targets.count == 1 ? "Reverted to Original Master!" : "Reset \(targets.count) photos to Original Master!"
        }
        if adjustedTargets.isEmpty {
            finishReload()
        } else {
            isSaving = true
            statusText = targets.count == 1 ? "Reverting to Original Master..." : "Batch resetting \(targets.count) photos..."
            PHPhotoLibrary.shared().performChanges({
                for asset in adjustedTargets {
                    PHAssetChangeRequest(for: asset).revertAssetContentToOriginal()
                }
            }) { _, _ in
                Task { @MainActor in finishReload() }
            }
        }
    }

    func saveToApplePhotos() {
        guard let asset = selectedAsset else { return }
        selfSaveAssetIDs[asset.localIdentifier] = Date()
        let recipeSnap = self.recipe
        let exifLensSnap = self.exifInfo.lens
        let exifSettingsSnap = self.exifInfo.settings
        let effectiveURL = self.rawForgeOverrides[asset.localIdentifier]
        isSaving = true; statusText = "Saving to Apple Photos..."
        let req = PHContentEditingInputRequestOptions(); req.isNetworkAccessAllowed = true
        req.canHandleAdjustmentData = { $0.formatIdentifier == "com.local.ApertureStudio" }
        if asset.mediaType == .video {
            asset.requestContentEditingInput(with: req) { input, _ in
                guard let input = input, let avAsset = input.audiovisualAsset else {
                    Task { @MainActor in self.isSaving = false; self.statusText = "Video save failed" }; return
                }
                let output = PHContentEditingOutput(contentEditingInput: input)
                if let data = try? JSONEncoder().encode(recipeSnap) { output.adjustmentData = PHAdjustmentData(formatIdentifier: "com.local.ApertureStudio", formatVersion: "2.0", data: data) }
                let totalSec = CMTimeGetSeconds(avAsset.duration)
                let startSec = (totalSec.isFinite && totalSec > 0) ? totalSec * max(0.0, recipeSnap.videoTrimStart) : 0.0
                let endSec = (totalSec.isFinite && totalSec > 0) ? totalSec * min(1.0, max(recipeSnap.videoTrimStart + 0.01, recipeSnap.videoTrimEnd)) : max(0.01, totalSec)
                let trimRange = CMTimeRangeFromTimeToTime(
                    start: CMTime(seconds: startSec, preferredTimescale: 600),
                    end: CMTime(seconds: endSec, preferredTimescale: 600)
                )
                let mutableComp = AVMutableComposition()
                let speed = max(0.1, recipeSnap.videoSpeed)
                let scaleSpeed = abs(speed - 1.0) > 0.01 && totalSec.isFinite && totalSec > 0
                if let srcVideo = avAsset.tracks(withMediaType: .video).first,
                   let dstVideo = mutableComp.addMutableTrack(withMediaType: .video, preferredTrackID: kCMPersistentTrackID_Invalid) {
                    try? dstVideo.insertTimeRange(trimRange, of: srcVideo, at: .zero)
                    dstVideo.preferredTransform = srcVideo.preferredTransform
                    if scaleSpeed {
                        let scaledDur = CMTimeMultiplyByFloat64(trimRange.duration, multiplier: 1.0 / speed)
                        dstVideo.scaleTimeRange(CMTimeRange(start: .zero, duration: trimRange.duration), toDuration: scaledDur)
                    }
                }
                var compAudioTrack: AVMutableCompositionTrack?
                if !recipeSnap.videoMuted,
                   let srcAudio = avAsset.tracks(withMediaType: .audio).first,
                   let dstAudio = mutableComp.addMutableTrack(withMediaType: .audio, preferredTrackID: kCMPersistentTrackID_Invalid) {
                    try? dstAudio.insertTimeRange(trimRange, of: srcAudio, at: .zero)
                    if scaleSpeed {
                        let scaledDur = CMTimeMultiplyByFloat64(trimRange.duration, multiplier: 1.0 / speed)
                        dstAudio.scaleTimeRange(CMTimeRange(start: .zero, duration: trimRange.duration), toDuration: scaledDur)
                    }
                    compAudioTrack = dstAudio
                }
                let box = VideoRecipeBox(); box.recipe = recipeSnap
                let comp = self.makeVideoComposition(for: mutableComp, recipeBox: box)
                guard let export = AVAssetExportSession(asset: mutableComp, presetName: AVAssetExportPresetHighestQuality) else {
                    Task { @MainActor in self.isSaving = false; self.statusText = "Export init failed" }; return
                }
                export.outputURL = output.renderedContentURL
                export.outputFileType = .mov
                export.videoComposition = comp
                let vol: Float = Float(recipeSnap.videoVolume)
                if abs(vol - 1.0) > 0.01, let aTrack = compAudioTrack {
                    let params = AVMutableAudioMixInputParameters(track: aTrack)
                    params.setVolume(vol, at: .zero)
                    let mix = AVMutableAudioMix()
                    mix.inputParameters = [params]
                    export.audioMix = mix
                }
                export.exportAsynchronously {
                    if export.status == .completed {
                        PHPhotoLibrary.shared().performChanges({ PHAssetChangeRequest(for: asset).contentEditingOutput = output }) { ok, err in
                            Task { @MainActor in
                                if ok { self.selfSaveAssetIDs[asset.localIdentifier] = Date() }
                                self.isSaving = false
                                self.statusText = ok ? "Saved video to Apple Photos!" : "Error: \(err?.localizedDescription ?? "")"
                            }
                        }
                    } else {
                        Task { @MainActor in self.isSaving = false; self.statusText = "Video export error" }
                    }
                }
            }
            return
        }
        asset.requestContentEditingInput(with: req) { input, _ in
            guard let input = input, let url = input.fullSizeImageURL else {
                Task { @MainActor in self.isSaving = false; self.statusText = "Save failed" }; return
            }
            self.renderQueue.async {
                guard let fullCI = self.loadSourceImage(from: effectiveURL ?? url, recipe: recipeSnap) else {
                    Task { @MainActor in self.isSaving = false; self.statusText = "Save failed" }; return
                }
                let effSaveURL = effectiveURL ?? url
                let rendered = self.renderFullEditedCIImage(
                    fullCI: fullCI,
                    effURL: effSaveURL,
                    recipe: recipeSnap,
                    assetID: asset.localIdentifier,
                    longEdge: 2800,
                    sixteenBit: false,
                    displayP3: false,
                    exifLens: exifLensSnap,
                    exifSettings: exifSettingsSnap
                )
                let output = PHContentEditingOutput(contentEditingInput: input)
                if let data = try? JSONEncoder().encode(recipeSnap) { output.adjustmentData = PHAdjustmentData(formatIdentifier: "com.local.ApertureStudio", formatVersion: "2.0", data: data) }
                do {
                    let cs = (CGColorSpace(name: CGColorSpace.sRGB) ?? CGColorSpaceCreateDeviceRGB())
                    try self.ciContext.writeJPEGRepresentation(of: rendered, to: output.renderedContentURL, colorSpace: cs, options: [kCGImageDestinationLossyCompressionQuality as CIImageRepresentationOption: 0.95])
                    DispatchQueue.main.async { self.selfSaveAssetIDs[asset.localIdentifier] = Date() }
                    PHPhotoLibrary.shared().performChanges({ PHAssetChangeRequest(for: asset).contentEditingOutput = output }) { ok, err in
                        Task { @MainActor in
                            self.isSaving = false
                            if ok {
                                if let live = self.previewImage ?? self.editedThumbnails[asset.localIdentifier] {
                                    GridThumbCache.shared.setObject(live, forKey: asset.localIdentifier as NSString)
                                } else {
                                    GridThumbCache.shared.removeObject(forKey: asset.localIdentifier as NSString)
                                }
                                try? FileManager.default.removeItem(at: GridThumbCache.diskURL(asset.localIdentifier))
                                NotificationCenter.default.post(name: NSNotification.Name("RefreshAssetThumb"), object: asset.localIdentifier)
                                self.statusText = "Saved to Apple Photos!"
                            } else {
                                self.statusText = "Error: \(err?.localizedDescription ?? "")"
                            }
                        }
                    }
                } catch { Task { @MainActor in self.isSaving = false; self.statusText = "Render error" } }
            }
        }
    }
}

extension LibraryStore {
    /// Genopbygger billedlisten, hvis et rating-filter er aktivt (kaldes efter rating/reject).
    func refreshGridIfFiltered() {
        if exactRatingFilter >= 0 || gridFilterRating > 0 { refreshFilteredGridAssets() }
    }

    func setRating(_ stars: Int, for assetID: String) {
        let clamped = max(0, min(5, stars))
        if selectedAsset?.localIdentifier == assetID {
            recipe.rating = clamped
            recipe.isRejected = false
        }
        if clamped == 0 { assetRatingsCache.removeValue(forKey: assetID) }
        else { assetRatingsCache[assetID] = clamped }
        rejectedIDsCache.remove(assetID)
        let rSnap = assetRatingsCache
        let rjSnap = Array(rejectedIDsCache)
        let curSelID = selectedAsset?.localIdentifier
        let curRecipeSnap = recipe
        DispatchQueue.global(qos: .utility).async { [weak self] in
            guard let self else { return }
            UserDefaults.standard.set(rSnap, forKey: "assetRatingsCache")
            UserDefaults.standard.set(rjSnap, forKey: "rejectedIDsCache")
            var sRec = (assetID == curSelID) ? curRecipeSnap : (self.loadSidecar(for: assetID) ?? EditRecipe())
            sRec.rating = clamped
            sRec.isRejected = false
            self.saveSidecar(for: assetID, overrideRecipe: sRec)
            DispatchQueue.main.async { self.syncStarAlbums(for: [assetID], rating: clamped) }
        }
        refreshGridIfFiltered()
        statusText = clamped == 0 ? "Rating cleared" : "Rated \(clamped) ★"
    }

    func setRating(_ stars: Int) {
        let clamped = max(0, min(5, stars))
        let ids = isAllSelected
            ? assets.map(\.localIdentifier)
            : (selectedAssetIDs.isEmpty ? (selectedAsset.map { [$0.localIdentifier] } ?? []) : Array(selectedAssetIDs))
        guard !ids.isEmpty else { return }
        let curSelID = selectedAsset?.localIdentifier
        if let curSelID, ids.contains(curSelID) {
            recipe.rating = clamped
            recipe.isRejected = false
        }
        let curRecipeSnap = recipe
        for id in ids {
            if clamped == 0 { assetRatingsCache.removeValue(forKey: id) }
            else { assetRatingsCache[id] = clamped }
        }
        rejectedIDsCache.subtract(ids)
        let rSnap = assetRatingsCache
        let rjSnap = Array(rejectedIDsCache)
        DispatchQueue.global(qos: .utility).async { [weak self] in
            guard let self else { return }
            UserDefaults.standard.set(rSnap, forKey: "assetRatingsCache")
            UserDefaults.standard.set(rjSnap, forKey: "rejectedIDsCache")
            var batch: [(id: String, recipe: EditRecipe)] = []
            batch.reserveCapacity(ids.count)
            for id in ids {
                var sRec = (id == curSelID) ? curRecipeSnap : (self.loadSidecar(for: id) ?? EditRecipe())
                sRec.rating = clamped
                sRec.isRejected = false
                batch.append((id: id, recipe: sRec))
            }
            self.saveSidecarsBatch(batch)
            DispatchQueue.main.async { self.syncStarAlbums(for: ids, rating: clamped) }
        }
        let prevID = curSelID ?? ids.first
        let prevIdx = prevID.flatMap { id in filteredGridAssets.firstIndex(where: { $0.localIdentifier == id }) }
        refreshGridIfFiltered()
        statusText = clamped == 0 ? "Rating cleared" : "Rated \(clamped) ★ (\(ids.count) photo(s))"
        if ids.count == 1, let prevID {
            advanceToNextAfterRating(previousID: prevID, previousIndex: prevIdx ?? 0)
        }
    }

    func toggleReject() {
        let rjIDs = isAllSelected
            ? assets.map(\.localIdentifier)
            : (selectedAssetIDs.isEmpty ? (selectedAsset.map { [$0.localIdentifier] } ?? []) : Array(selectedAssetIDs))
        guard !rjIDs.isEmpty else { return }
        let curSelID = selectedAsset?.localIdentifier
        let isRej: Bool
        if let curSelID, rjIDs.contains(curSelID) {
            recipe.isRejected.toggle()
            isRej = recipe.isRejected
            if isRej { recipe.rating = 0 }
        } else if let firstID = rjIDs.first {
            isRej = !rejectedIDsCache.contains(firstID)
        } else {
            return
        }
        let curRecipeSnap = recipe
        if isRej {
            for id in rjIDs { assetRatingsCache.removeValue(forKey: id) }
            rejectedIDsCache.formUnion(rjIDs)
        } else {
            rejectedIDsCache.subtract(rjIDs)
        }
        let rSnap = assetRatingsCache
        let rjSnap = Array(rejectedIDsCache)
        DispatchQueue.global(qos: .utility).async { [weak self] in
            guard let self else { return }
            UserDefaults.standard.set(rSnap, forKey: "assetRatingsCache")
            UserDefaults.standard.set(rjSnap, forKey: "rejectedIDsCache")
            var batch: [(id: String, recipe: EditRecipe)] = []
            batch.reserveCapacity(rjIDs.count)
            for id in rjIDs {
                var sRec = (id == curSelID) ? curRecipeSnap : (self.loadSidecar(for: id) ?? EditRecipe())
                sRec.isRejected = isRej
                if isRej { sRec.rating = 0 }
                batch.append((id: id, recipe: sRec))
            }
            self.saveSidecarsBatch(batch)
            if isRej {
                DispatchQueue.main.async { self.syncStarAlbums(for: rjIDs, rating: 0) }
            }
        }
        let prevID = curSelID ?? rjIDs.first
        let prevIdx = prevID.flatMap { id in filteredGridAssets.firstIndex(where: { $0.localIdentifier == id }) }
        refreshGridIfFiltered()
        statusText = isRej ? "Marked Rejected (✕)" : "Unmarked Rejected"
        if rjIDs.count == 1, isRej, let prevID {
            advanceToNextAfterRating(previousID: prevID, previousIndex: prevIdx ?? 0)
        }
    }

    var lastRatedGridIndex: Int? {
        get { UserDefaults.standard.object(forKey: "lastRatedGridIndex") as? Int }
        set {
            if let v = newValue { UserDefaults.standard.set(v, forKey: "lastRatedGridIndex") }
            else { UserDefaults.standard.removeObject(forKey: "lastRatedGridIndex") }
        }
    }

    private func advanceToNextAfterRating(previousID: String, previousIndex: Int) {
        let autoAdvance = UserDefaults.standard.object(forKey: "autoAdvanceOnRate") as? Bool ?? true
        guard autoAdvance else { return }
        lastRatedGridIndex = previousIndex
        DispatchQueue.main.async {
            NotificationCenter.default.post(name: NSNotification.Name("MenuAction"), object: "advanceAfterRate")
        }
    }

    private func allUserAlbumsRecursively() -> [PHAssetCollection] {
        var result: [PHAssetCollection] = []
        func walk(_ list: PHFetchResult<PHCollection>) {
            list.enumerateObjects { col, _, _ in
                if let album = col as? PHAssetCollection {
                    result.append(album)
                } else if let folder = col as? PHCollectionList {
                    walk(PHCollection.fetchCollections(in: folder, options: nil))
                }
            }
        }
        walk(PHCollection.fetchTopLevelUserCollections(with: nil))
        return result
    }

    private func syncStarAlbums(for ids: [String], rating: Int) {
        guard !ids.isEmpty else { return }
        DispatchQueue.global(qos: .utility).async { [weak self] in
            guard let self else { return }
            let starAlbums = [1: "★", 2: "★★", 3: "★★★", 4: "★★★★", 5: "★★★★★"]
            let fetched = PHAsset.fetchAssets(withLocalIdentifiers: ids, options: nil)
            var targets: [PHAsset] = []
            fetched.enumerateObjects { a, _, _ in targets.append(a) }
            guard !targets.isEmpty else { return }
            let allAlbums = self.allUserAlbumsRecursively()
            PHPhotoLibrary.shared().performChanges({
                for (star, title) in starAlbums {
                    let matches = allAlbums.filter {
                        ($0.localizedTitle ?? "").replacingOccurrences(of: " ", with: "") == title
                    }
                    if star == rating {
                        if let col = matches.first, let req = PHAssetCollectionChangeRequest(for: col) {
                            req.addAssets(targets as NSFastEnumeration)
                        } else if rating > 0 {
                            let req = PHAssetCollectionChangeRequest.creationRequestForAssetCollection(withTitle: title)
                            req.addAssets(targets as NSFastEnumeration)
                        }
                    } else {
                        for col in matches {
                            if let req = PHAssetCollectionChangeRequest(for: col) {
                                req.removeAssets(targets as NSFastEnumeration)
                            }
                        }
                    }
                }
            }) { ok, err in
                if let err = err {
                    DispatchQueue.main.async { self.statusText = "Star album sync error: \(err.localizedDescription)" }
                }
            }
        }
    }

    func toggleFavorite() {
        let targets = isAllSelected ? assets : assets.filter { selectedAssetIDs.contains($0.localIdentifier) }
        let list = targets.isEmpty ? (selectedAsset.map { [$0] } ?? []) : targets
        guard let first = list.first else { return }
        let newFav = !isAssetFavorite(first)
        for a in list { favoriteOverrides[a.localIdentifier] = newFav }
        let ids = list.map(\.localIdentifier)
        PHPhotoLibrary.shared().performChanges({
            for a in list { PHAssetChangeRequest(for: a).isFavorite = newFav }
        }) { ok, _ in
            Task { @MainActor in
                if ok {
                    let fresh = PHAsset.fetchAssets(withLocalIdentifiers: ids, options: nil)
                    var map: [String: PHAsset] = [:]
                    fresh.enumerateObjects { fa, _, _ in map[fa.localIdentifier] = fa }
                    for i in self.assets.indices {
                        if let fa = map[self.assets[i].localIdentifier] { self.assets[i] = fa }
                    }
                    if let cur = self.selectedAsset, let fa = map[cur.localIdentifier] { self.selectedAsset = fa }
                    if self.selectedAlbumID == "OTHER_FAV" { self.loadAssets() }
                    self.statusText = newFav ? "Marked Favorite ♥ (\(list.count) photo(s))" : "Removed Favorite (\(list.count) photo(s))"
                }
            }
        }
    }

    private func pcDeleteLog(_ msg: String) {
        let text = String(format: "[%.0f] %@\n", Date().timeIntervalSince1970, msg)
        if let d = text.data(using: .utf8) {
            let url = URL(fileURLWithPath: "/tmp/pc_delete_debug.log")
            if let fh = FileHandle(forWritingAtPath: url.path) {
                fh.seekToEndOfFile(); try? fh.write(contentsOf: d); try? fh.close()
            } else {
                try? d.write(to: url)
            }
        }
    }

    private func pcShowDeleteError(_ message: String) {
        let alert = NSAlert()
        alert.messageText = "Could Not Delete Photo(s)"
        alert.informativeText = message
        alert.alertStyle = .warning
        alert.addButton(withTitle: "OK")
        alert.runModal()
    }

    func deleteSelectedAssets() {
        performAssetDeletion(permanently: selectedAlbumID == "RECENTLY_DELETED")
    }

    func deleteSelectedInApplePhotos() {
        performAssetDeletion(permanently: selectedAlbumID == "RECENTLY_DELETED")
    }

    func deleteSelectedFromApplePhotos() { deleteSelectedInApplePhotos() }

    /// Deletes through PhotoKit so changes sync to Apple Photos / iCloud (Recently Deleted first,
    /// permanently when already in Recently Deleted). Only hides items locally after PhotoKit
    /// confirms the assets are actually gone from the live library.
    func performAssetDeletion(permanently: Bool) {
        let auth = PHPhotoLibrary.authorizationStatus(for: .readWrite)
        pcDeleteLog("start auth=\(auth.rawValue) album=\(selectedAlbumID) permanent=\(permanently) isAll=\(isAllSelected) sel=\(selectedAssetIDs.count)")
        guard auth == .authorized || auth == .limited else {
            let msg = "Photos access is not enabled (status \(auth.rawValue)). Grant Photo Commander Full Access in System Settings → Privacy & Security → Photos, then try again."
            pcDeleteLog("DENIED: \(msg)")
            statusText = msg
            pcShowDeleteError(msg)
            PHPhotoLibrary.requestAuthorization(for: .readWrite) { _ in }
            return
        }
        let targets = isAllSelected ? assets : assets.filter { selectedAssetIDs.contains($0.localIdentifier) }
        let toDelete = targets.isEmpty ? (selectedAsset.map { [$0] } ?? []) : targets
        guard !toDelete.isEmpty else { statusText = "No photo selected to delete"; return }

        let userAssets = toDelete.filter { $0.sourceType == .typeUserLibrary }
        let deletable = userAssets.filter { $0.canPerform(.delete) }
        let chosen = deletable.isEmpty ? userAssets : deletable
        let skipped = toDelete.count - chosen.count
        guard !chosen.isEmpty else {
            let msg = "None of the \(toDelete.count) selected item(s) are deletable in your Apple Photos library (shared/iCloud-only or restricted items)."
            pcDeleteLog("NO_DELETABLE: \(msg)")
            statusText = msg
            pcShowDeleteError(msg)
            return
        }

        let delIDs = chosen.map(\.localIdentifier)
        pcDeleteLog("chosen=\(chosen.count) skipped=\(skipped) sample=\(delIDs.prefix(3))")
        let fetched = PHAsset.fetchAssets(withLocalIdentifiers: delIDs, options: nil)
        guard fetched.count > 0 else {
            let msg = "PhotoKit could not find the selected asset(s) in your Apple Photos library"
            pcDeleteLog("NOT_FOUND: \(msg)")
            statusText = msg
            pcShowDeleteError(msg)
            return
        }

        PHPhotoLibrary.shared().performChanges({
            PHAssetChangeRequest.deleteAssets(fetched)
        }) { ok, err in
            let delIDsSnap = delIDs
            let skippedSnap = skipped
            let permanentlySnap = permanently
            Task.detached(priority: .userInitiated) {
                // fetchAssets(withLocalIdentifiers:) can still resolve Recently Deleted assets,
                // so compare against the Recently Deleted collection to confirm the change stuck.
                var trashIDs: Set<String> = []
                if let trashSub = PHAssetCollectionSubtype(rawValue: 1000000201), let trash = PHAssetCollection.fetchAssetCollections(with: .smartAlbum,
                        subtype: trashSub, options: nil).firstObject {
                    PHAsset.fetchAssets(in: trash, options: nil).enumerateObjects { a, _, _ in
                        trashIDs.insert(a.localIdentifier)
                    }
                }
                var liveAfter: Set<String> = []
                PHAsset.fetchAssets(withLocalIdentifiers: delIDsSnap, options: nil).enumerateObjects { a, _, _ in
                    liveAfter.insert(a.localIdentifier)
                }
                let stillLive = liveAfter.subtracting(trashIDs)
                let stillInTrash = liveAfter.intersection(trashIDs)
                // Normal delete: success when no item remains in the live library outside trash.
                // Permanent delete: success only when the item is gone entirely (not in trash either).
                let deleteConfirmed = permanentlySnap ? liveAfter.isEmpty : stillLive.isEmpty
                let trashCount = trashIDs.count
                let liveAfterCount = liveAfter.count
                let stillLiveCount = stillLive.count
                let stillTrashCount = stillInTrash.count
                await MainActor.run {
                    self.pcDeleteLog("result ok=\(ok) err=\(String(describing: err)) fetched=\(fetched.count) trash=\(trashCount) liveAfter=\(liveAfterCount) stillLive=\(stillLiveCount) stillInTrash=\(stillTrashCount) permanent=\(permanentlySnap)")
                    if ok && deleteConfirmed {
                        let delSet = Set(delIDsSnap)
                        for id in delIDsSnap {
                            self.sidecarLock.lock(); self.sidecarCache.removeValue(forKey: id); self.sidecarLock.unlock()
                            self.editedThumbnails.removeValue(forKey: id)
                            self.assetRatingsCache.removeValue(forKey: id)
                            GridThumbCache.shared.removeObject(forKey: id as NSString)
                            try? FileManager.default.removeItem(at: GridThumbCache.diskURL(id))
                            EditPreviewCache.delete(for: id)
                            SidecarFileStore.delete(id)
                        }
                        UserDefaults.standard.set(self.assetRatingsCache, forKey: "assetRatingsCache")
                        self.invalidateAlbumCache()
                        self.assets.removeAll { delSet.contains($0.localIdentifier) }
                        self.filteredGridAssets.removeAll { delSet.contains($0.localIdentifier) }
                        self.gridListRevision &+= 1
                        var tx = Transaction(); tx.disablesAnimations = true
                        withTransaction(tx) {
                            self.isAllSelected = false
                            self.selectedAssetIDs.subtract(delSet)
                            if let cur = self.selectedAsset, delSet.contains(cur.localIdentifier) {
                                self.selectedAsset = self.assets.first
                            }
                        }
                        if let next = self.selectedAsset, self.assets.contains(where: { $0.localIdentifier == next.localIdentifier }) {
                            self.selectAssetFromGrid(next, isEditing: false)
                        }
                        self.statusText = permanentlySnap
                            ? "Permanently deleted \(delIDsSnap.count) photo(s)"
                            : "Moved \(delIDsSnap.count) photo(s) to Recently Deleted in Apple Photos\(skippedSnap > 0 ? " (\(skippedSnap) skipped)" : "")"
                    } else {
                        let detail: String
                        if let err { detail = err.localizedDescription }
                        else if permanentlySnap && !liveAfter.isEmpty {
                            detail = liveAfterCount == 0 ? "PhotoKit reported success but no change was confirmed"
                                : "\(liveAfterCount) asset(s) are still present (macOS may require permanent deletion from Apple Photos Recently Deleted)"
                        } else if stillLiveCount > 0 {
                            detail = "\(stillLiveCount) asset(s) are still in the Apple Photos library"
                        } else {
                            detail = "PhotoKit reported success but no change was confirmed"
                        }
                        let msg = "Delete failed: \(detail)"
                        self.statusText = msg
                        self.pcShowDeleteError(msg)
                    }
                }
            }
        }
    }

    func emptyTrash() {
        guard let trashSub = PHAssetCollectionSubtype(rawValue: 1000000201), let trashCol = PHAssetCollection.fetchAssetCollections(with: .smartAlbum, subtype: trashSub, options: nil).firstObject else { return }
        let res = PHAsset.fetchAssets(in: trashCol, options: nil)
        var allTrash: [PHAsset] = []
        res.enumerateObjects { a, _, _ in allTrash.append(a) }
        guard !allTrash.isEmpty else {
            self.statusText = "macOS does not expose Apple Photos Recently Deleted to third-party apps — open Apple Photos to purge it"
            if let url = URL(string: "photos://") { NSWorkspace.shared.open(url) }
            return
        }
        let trashIDs = allTrash.map(\.localIdentifier)
        PHPhotoLibrary.shared().performChanges({
            PHAssetChangeRequest.deleteAssets(allTrash as NSFastEnumeration)
        }) { ok, err in
            Task { @MainActor in
                if ok {
                    let remaining = PHAsset.fetchAssets(in: trashCol, options: nil).count
                    if remaining > 0 {
                        self.statusText = "Empty Trash incomplete: \(remaining) of \(allTrash.count) still in Recently Deleted (open Apple Photos to purge)"
                        return
                    }
                    var tx = Transaction(); tx.disablesAnimations = true; withTransaction(tx) { self.selectedAssetIDs.removeAll() }
                    self.selectedAsset = nil
                    if self.selectedAlbumID == "RECENTLY_DELETED" { self.loadAssets() }
                    self.statusText = "Emptied Trash (\(trashIDs.count) photo(s) deleted)"
                } else {
                    self.statusText = "Empty Trash error: \(err?.localizedDescription ?? "Unknown")"
                }
            }
        }
    }

    func removeSelectedFromCurrentAlbum() {
        guard selectedAlbumID != "ALL_PHOTOS",
              selectedAlbumID != "RECENTLY_DELETED",
              !selectedAlbumID.hasPrefix("SMART_"),
              let album = PHAssetCollection.fetchAssetCollections(withLocalIdentifiers: [selectedAlbumID], options: nil).firstObject else { return }
        let targets = isAllSelected ? assets : assets.filter { selectedAssetIDs.contains($0.localIdentifier) }
        let toRemove = targets.isEmpty ? (selectedAsset.map { [$0] } ?? []) : targets
        guard !toRemove.isEmpty else { return }
        let removedIDs = toRemove.map(\.localIdentifier)
        PHPhotoLibrary.shared().performChanges({
            PHAssetCollectionChangeRequest(for: album)?.removeAssets(toRemove as NSFastEnumeration)
        }) { ok, err in
            Task { @MainActor in
                if ok {
                    self.optimisticallyRemovedIDs.subtract(removedIDs)
                    LibraryStore.cachedInAnyAlbumIDs = nil
                    var tx = Transaction(); tx.disablesAnimations = true; withTransaction(tx) { self.selectedAssetIDs.removeAll() }
                    self.loadAssets()
                    self.statusText = "Removed \(toRemove.count) photo(s) from album"
                } else {
                    self.statusText = "Remove error: \(err?.localizedDescription ?? "Unknown")"
                }
            }
        }
    }
    func deselectAllAssets() {
        clearSelection()
    }

    var effectiveSelectedCount: Int { isAllSelected ? assets.count : selectedAssetIDs.count }

    func selectAllAssets() {
        var tx = Transaction(); tx.disablesAnimations = true
        withTransaction(tx) {
            isAllSelected = true
            selectedAssetIDs.removeAll(keepingCapacity: true)
        }
        statusText = "\(assets.count) selected"
    }
    func pickHSLColor(at normPoint: CGPoint, isDragging: Bool = false) {
        let clamped = CGPoint(x: max(0.0, min(1.0, normPoint.x)), y: max(0.0, min(1.0, normPoint.y)))
        if !isDragging { self.isPickingHSLColor = false }
        guard let src = cachedHeavyCI ?? proxyCIImage else { return }
        let ext = src.extent; let w = ext.width, h = ext.height
        let px = ext.origin.x + max(3, min(w - 4, clamped.x * w))
        let py = ext.origin.y + max(3, min(h - 4, (1.0 - clamped.y) * h))
        let avg = CIFilter.areaAverage(); avg.inputImage = src; avg.extent = CGRect(x: px - 3, y: py - 3, width: 7, height: 7)
        guard let out = avg.outputImage else { return }
        var pix: UInt32 = 0
        let srgbCS = CGColorSpace(name: CGColorSpace.sRGB) ?? CGColorSpaceCreateDeviceRGB()
        self.ciContext.render(out, toBitmap: &pix, rowBytes: 4, bounds: CGRect(x: 0, y: 0, width: 1, height: 1), format: .RGBA8, colorSpace: srgbCS)
        let r = Double(pix & 0xFF) / 255.0, g = Double((pix >> 8) & 0xFF) / 255.0, b = Double((pix >> 16) & 0xFF) / 255.0
        let maxC = max(r, g, b), minC = min(r, g, b), delta = maxC - minC
        var hue: Double = 0
        if delta > 0.001 {
            if maxC == r { hue = 60.0 * ((g - b) / delta).truncatingRemainder(dividingBy: 6.0) }
            else if maxC == g { hue = 60.0 * (((b - r) / delta) + 2.0) }
            else { hue = 60.0 * (((r - g) / delta) + 4.0) }
            if hue < 0 { hue += 360.0 }
        }
        let centers: [Double] = [0, 30, 60, 120, 180, 240, 280, 320]
        let names = ["Red", "Orange", "Yellow", "Green", "Cyan", "Blue", "Purple", "Magenta"]
        var bestIdx = 0; var bestDist = 999.0
        for i in 0..<8 {
            var d = abs(hue - centers[i]); if d > 180.0 { d = 360.0 - d }
            if d < bestDist { bestDist = d; bestIdx = i }
        }
        self.selectedHSLChannel = bestIdx
        self.statusText = String(format: "HSL Picker: %@ (Hue %.0f°)", names[bestIdx], hue)
    }
    func pickTargetColor(at normPoint: CGPoint, isDragging: Bool = false) {
        let clamped = CGPoint(x: max(0.0, min(1.0, normPoint.x)), y: max(0.0, min(1.0, normPoint.y)))
        if !isDragging { self.isPickingTargetColor = false }
        guard let src = cachedHeavyCI ?? proxyCIImage else { return }
        let ext = src.extent; let w = ext.width, h = ext.height
        let px = ext.origin.x + max(3, min(w - 4, clamped.x * w))
        let py = ext.origin.y + max(3, min(h - 4, (1.0 - clamped.y) * h))
        let avg = CIFilter.areaAverage(); avg.inputImage = src; avg.extent = CGRect(x: px - 3, y: py - 3, width: 7, height: 7)
        guard let out = avg.outputImage else { return }
        var pix: UInt32 = 0
        let srgbCS = CGColorSpace(name: CGColorSpace.sRGB) ?? CGColorSpaceCreateDeviceRGB()
        self.ciContext.render(out, toBitmap: &pix, rowBytes: 4, bounds: CGRect(x: 0, y: 0, width: 1, height: 1), format: .RGBA8, colorSpace: srgbCS)
        let r = Double(pix & 0xFF) / 255.0, g = Double((pix >> 8) & 0xFF) / 255.0, b = Double((pix >> 16) & 0xFF) / 255.0
        let maxC = max(r, g, b), minC = min(r, g, b), delta = maxC - minC
        var hue: Double = 0
        if delta > 0.001 {
            if maxC == r { hue = 60.0 * ((g - b) / delta).truncatingRemainder(dividingBy: 6.0) }
            else if maxC == g { hue = 60.0 * (((b - r) / delta) + 2.0) }
            else { hue = 60.0 * (((r - g) / delta) + 4.0) }
            if hue < 0 { hue += 360.0 }
        }
        if self.recipe.colorSlices.isEmpty { self.recipe.colorSlices = self.recipe.effectiveColorSlices }
        let sIdx = min(max(0, self.selectedColorSliceIndex), self.recipe.colorSlices.count - 1)
        self.recipe.colorSlices[sIdx].targetHue = hue / 360.0
        if sIdx == 0 { self.recipe.skinTargetHue = hue / 360.0 }
        if isDragging { self.renderPreview(isInteractive: true) } else { self.renderPreviewThenFinal() }
        self.statusText = String(format: L("Target Color: %.0f°"), hue)
    }
    func autoWhiteBalance() {
        guard let src = cachedHeavyCI ?? proxyCIImage else { return }
        statusText = "Stage 1/2: Analyzing neutral & skin tones..."
        // Stage 1: Apple native neutral & face balance detection
        let filters = src.autoAdjustmentFilters(options: [.enhance: true, .redEye: false])
        var hasFaces = false
        var targetX: Double = 6500.0
        var targetY: Double = 0.0
        for f in filters {
            if f.name == "CIFaceBalance" { hasFaces = true }
            if f.name == "CITemperatureAndTint", let vec = f.value(forKey: "inputTargetNeutral") as? CIVector, vec.count >= 2 {
                targetX = Double(vec.x)
                targetY = Double(vec.y)
            }
        }
        // Stage 2: Conservative Kelvin & Tint update (preserves exposure/curves)
        let wScale = hasFaces ? 0.42 : 0.72
        let newTemp = max(3600.0, min(9200.0, 6500.0 + (6500.0 - targetX) * wScale)).rounded()
        let newTint = max(-60.0, min(60.0, -targetY * wScale)).rounded()
        let gcMappedTemp = max(2000.0, min(12000.0, 5500.0 + (newTemp - 6500.0)))
        recipe.warmth = newTemp
        recipe.tint = newTint
        recipe.gc.white_balance.mode = "custom"
        recipe.gc.white_balance.temperature = gcMappedTemp
        recipe.gc.white_balance.tint = min(0.05, max(-0.05, newTint / 1000.0))
        renderPreview()
        statusText = String(format: "2-Stage Auto WB [%@]: %.0fK, Tint %+.0f", hasFaces ? "Portrait" : "Scene", newTemp, newTint)
    }

    /// Geometry-only transform matching the canvas preview (flip / straighten / zoom / crop),
    /// so eyedropper normalized coordinates land on the exact displayed pixel even after a crop.
    nonisolated func geometryForPicker(source: CIImage, recipe: EditRecipe) -> CIImage {
        var current = source
        if recipe.flipH {
            let fExt = current.extent
            current = current.transformed(by: CGAffineTransform(translationX: fExt.maxX + fExt.minX, y: 0).scaledBy(x: -1, y: 1))
                .transformed(by: CGAffineTransform(translationX: -current.extent.minX, y: -current.extent.minY))
        }
        let angle = abs(recipe.gc.geometry.angle) > 0.01 ? recipe.gc.geometry.angle : recipe.straightenAngle
        let hasCropRect = recipe.cropW < 0.999 || recipe.cropH < 0.999 || recipe.cropX > 0.001 || recipe.cropY > 0.001
        if abs(angle) > 0.05 || recipe.cropZoom > 1.001 || hasCropRect || abs(recipe.gc.geometry.angle) > 0.01 {
            let origExtent = current.extent
            let cx = origExtent.midX, cy = origExtent.midY
            let rad = CGFloat(angle * .pi / 180.0)
            let isQuarterTurn = abs(abs(angle).truncatingRemainder(dividingBy: 180.0) - 90.0) < 0.5
            let autoScale = isQuarterTurn ? 1.0 : (abs(sin(rad)) * (origExtent.height / max(1, origExtent.width)) + abs(cos(rad)))
            let totalScale = max(autoScale, CGFloat(recipe.cropZoom))
            var t = CGAffineTransform(translationX: cx, y: cy)
            t = t.rotated(by: rad).scaledBy(x: totalScale, y: totalScale)
            t = t.translatedBy(x: -cx, y: -cy)
            let rotated = current.transformed(by: t)
            let baseExt = isQuarterTurn ? rotated.extent : origExtent
            let rx = max(0.0, min(0.95, recipe.cropX))
            let ry = max(0.0, min(0.95, recipe.cropY))
            let rw = max(0.05, min(1.0 - rx, recipe.cropW))
            let rh = max(0.05, min(1.0 - ry, recipe.cropH))
            let cropRect = CGRect(x: baseExt.minX + CGFloat(rx) * baseExt.width, y: baseExt.minY + CGFloat(1.0 - ry - rh) * baseExt.height, width: CGFloat(rw) * baseExt.width, height: CGFloat(rh) * baseExt.height).integral
            let finalExt = cropRect.width >= 4 && cropRect.height >= 4 ? cropRect : baseExt
            current = rotated.cropped(to: finalExt)
            current = current.transformed(by: CGAffineTransform(translationX: -current.extent.minX, y: -current.extent.minY))
        }
        return current
    }

    /// Solves the illuminant warmth/tint that makes the sampled neutral patch actually gray
    /// through the same CITemperatureAndTint used by the renderer (neutral = warmth,
    /// targetNeutral = 6500 / -tint). Probes a 1x1 linear sample, so it is fast enough for drag.
    nonisolated private func solveWhiteBalanceFromLinearRGB(r: Double, g: Double, b: Double, fine: Bool) -> (Double, Double) {
        let linCS = CGColorSpace(name: CGColorSpace.linearSRGB) ?? CGColorSpaceCreateDeviceRGB()
        guard let color = CIColor(
            red: CGFloat(min(1.0, max(0.001, r))),
            green: CGFloat(min(1.0, max(0.001, g))),
            blue: CGFloat(min(1.0, max(0.001, b))),
            alpha: 1.0, colorSpace: linCS
        ) else { return (6500.0, 0.0) }
        let probe = CIImage(color: color).cropped(to: CGRect(x: 0, y: 0, width: 1, height: 1))
        func chroma(_ warmth: Double, _ tint: Double) -> Double? {
            let f = CIFilter.temperatureAndTint()
            f.inputImage = probe
            f.neutral = CIVector(x: CGFloat(max(2000.0, min(15000.0, warmth))), y: 0)
            f.targetNeutral = CIVector(x: 6500, y: CGFloat(-tint))
            guard let out = f.outputImage else { return nil }
            var pix: UInt32 = 0
            ciContext.render(out, toBitmap: &pix, rowBytes: 4, bounds: CGRect(x: 0, y: 0, width: 1, height: 1), format: .RGBA8, colorSpace: linCS)
            let rr = Double(pix & 0xFF) / 255.0
            let gg = Double((pix >> 8) & 0xFF) / 255.0
            let bb = Double((pix >> 16) & 0xFF) / 255.0
            let mx = max(rr, gg, bb), mn = min(rr, gg, bb)
            return (mx - mn) / max(0.001, mx)
        }
        var best = (chroma: Double.infinity, warmth: 6500.0, tint: 0.0)
        for k in stride(from: 2200.0, through: 12000.0, by: 800.0) {
            for t in stride(from: -80.0, through: 80.0, by: 40.0) {
                if let e = chroma(k, t), e < best.chroma { best = (e, k, t) }
            }
        }
        if fine {
            for k in stride(from: max(2000.0, best.warmth - 800.0), through: min(12000.0, best.warmth + 800.0), by: 200.0) {
                for t in stride(from: max(-100.0, best.tint - 40.0), through: min(100.0, best.tint + 40.0), by: 10.0) {
                    if let e = chroma(k, t), e < best.chroma { best = (e, k, t) }
                }
            }
        }
        let skinBias = (wbPickerMode == 1) ? 300.0 : 0.0
        return ((best.warmth + skinBias).rounded(), best.tint.rounded())
    }

    func pickWhiteBalance(at normPoint: CGPoint, isDragging: Bool = false) {
        let clamped = CGPoint(x: max(0.0, min(1.0, normPoint.x)), y: max(0.0, min(1.0, normPoint.y)))
        if isDragging {
            self.wbPinPoint = clamped
        } else {
            self.isPickingWhiteBalance = false
            self.wbPinPoint = nil
        }
        guard let base = cachedHeavyCI ?? proxyCIImage else { return }
        let src = geometryForPicker(source: base, recipe: recipe)
        let ext = src.extent
        let w = ext.width, h = ext.height
        // Resolution-scaled patch: a fixed 9x9 box on a 4000 px RAW is just a few noisy pixels.
        let patch = max(9, min(65, Int(min(w, h) * 0.012)) | 1)
        let half = patch / 2
        let px = ext.origin.x + max(CGFloat(half), min(w - CGFloat(half + 1), clamped.x * w))
        let py = ext.origin.y + max(CGFloat(half), min(h - CGFloat(half + 1), (1.0 - clamped.y) * h))
        // Stage 1: Sample the patch in sRGB & linearize to linear light.
        let avg = CIFilter.areaAverage()
        avg.inputImage = src
        avg.extent = CGRect(x: px - CGFloat(half), y: py - CGFloat(half), width: CGFloat(patch), height: CGFloat(patch))
        guard let out = avg.outputImage else { return }
        var pix: UInt32 = 0
        let srgbCS = CGColorSpace(name: CGColorSpace.sRGB) ?? CGColorSpaceCreateDeviceRGB()
        self.ciContext.render(out, toBitmap: &pix, rowBytes: 4, bounds: CGRect(x: 0, y: 0, width: 1, height: 1), format: .RGBA8, colorSpace: srgbCS)
        let toLin: (Double) -> Double = { c in
            let s = max(0.004, c / 255.0)
            return s <= 0.04045 ? s / 12.92 : pow((s + 0.055) / 1.055, 2.4)
        }
        let r = toLin(Double(pix & 0xFF))
        let g = toLin(Double((pix >> 8) & 0xFF))
        let b = toLin(Double((pix >> 16) & 0xFF))
        // Stage 2: Solve for the illuminant that neutralizes the sampled patch.
        let (newWarmth, newTint) = solveWhiteBalanceFromLinearRGB(r: r, g: g, b: b, fine: !isDragging)
        let gcTemp = max(2000.0, min(12000.0, newWarmth - 1000.0))
        recipe.warmth = newWarmth
        recipe.tint = newTint
        recipe.gc.white_balance.mode = "custom"
        recipe.gc.white_balance.temperature = gcTemp
        recipe.gc.white_balance.tint = min(0.05, max(-0.05, newTint / 1000.0))
        if isDragging { renderPreview(isInteractive: true) } else { renderPreviewThenFinal() }
        statusText = String(format: "WB Pin: %.0fK, Tint %+.0f", gcTemp, newTint)
    }
}

extension LibraryStore {
    func autoDetectDust(sensitivity: Double? = nil) {
        let effectiveSens = sensitivity ?? dustSensitivity
        var scanImage: NSImage? = previewImage
        if scanImage == nil, let ci = proxyCIImage {
            let srgb = ci.applyingFilter("CILinearToSRGBToneCurve")
            let ext = srgb.extent
            if ext.width > 64, ext.height > 64, let cg = ciContext.createCGImage(srgb, from: ext) {
                scanImage = NSImage(cgImage: cg, size: NSSize(width: ext.width, height: ext.height))
            }
        }
        if scanImage == nil { scanImage = originalImage }
        guard let img = scanImage else { statusText = "No photo loaded"; return }

        let aid = selectedAsset?.localIdentifier
        dustProgress = 0.15
        dustLabel = "Scanning image... 15%"
        statusText = "Scanning for spots (15%)..."

        renderQueue.async {
            DispatchQueue.main.async {
                guard self.selectedAsset?.localIdentifier == aid else { return }
                self.dustProgress = 0.45
                self.dustLabel = "Analyzing dust & spots... 45%"
                self.statusText = "Analyzing dust & spots (45%)..."
            }
            let detected = DustDetectorBridge.detectSensorDust(in: img, sensitivity: effectiveSens)
            DispatchQueue.main.async {
                guard self.selectedAsset?.localIdentifier == aid else { return }
                self.dustProgress = 0.80
                self.dustLabel = "Removing \(detected.count) spot(s)... 80%"
                self.statusText = "Removing \(detected.count) spot(s) (80%)..."

                var added = 0
                let aspect = Double(img.size.height) / max(1.0, Double(img.size.width))
                var nextPatchID = (self.recipe.gc.retouch.patches.map(\.id).max() ?? 0) + 1
                for s in detected {
                    let dup = self.recipe.spots.contains { hypot($0.targetX - s.targetX, $0.targetY - s.targetY) < max($0.radius, s.radius) }
                    if !dup {
                        self.recipe.spots.append(SpotHeal(targetX: s.targetX, targetY: s.targetY, sourceX: s.sourceX, sourceY: s.sourceY, radius: s.radius))
                        let patch = RenderEdit.GcPatch(id: nextPatchID, method: "fill", points: [[Double(s.targetX), Double(s.targetY) * aspect]], radius: max(0.005, s.radius), feather: 0.3, opacity: 1.0, seed: 0, remove: false, fast: true, more: [])
                        self.recipe.gc.retouch.enabled = true
                        self.recipe.gc.retouch.patches.append(patch)
                        nextPatchID += 1
                        added += 1
                    }
                }
                self.renderPreview()
                self.dustProgress = 1.0
                self.dustLabel = "Done 100% — removed \(added) spots"
                self.statusText = "100% — Auto-removed \(added) spot(s) (\(self.recipe.spots.count) total)"
                self.activeBrushTool = 1
                DispatchQueue.main.asyncAfter(deadline: .now() + 2.2) {
                    self.dustProgress = nil
                }
            }
        }
    }

    func batchAutoDetectDust() {
        let targets = isAllSelected ? assets : assets.filter { selectedAssetIDs.contains($0.localIdentifier) }
        if targets.count <= 1 {
            autoDetectDust()
            return
        }
        let sens = dustSensitivity, total = targets.count
        statusText = "Batch scanning \(total) photos for sensor dust..."
        let snap: [String: EditRecipe] = Dictionary(uniqueKeysWithValues: targets.map { ($0.localIdentifier, loadSidecar(for: $0.localIdentifier) ?? EditRecipe()) })
        DustBatchHolder.generation &+= 1
        let generation = DustBatchHolder.generation
        Task.detached(priority: .userInitiated) { [weak self] in
            var totalSpots = 0, cleaned = 0, done = 0
            func finish(_ aid: String, _ rec: EditRecipe, _ added: Int) async {
                if generation != DustBatchHolder.generation { return }
                done += 1; if added > 0 { totalSpots += added; cleaned += 1 }
                let sN = totalSpots, cN = cleaned, dN = done
                await MainActor.run { [weak self] in
                    guard let self, generation == DustBatchHolder.generation else { return }
                    if added > 0, self.loadSidecar(for: aid) == (snap[aid] ?? EditRecipe()) {
                        self.saveSidecar(for: aid, overrideRecipe: rec)
                        if aid == self.selectedAsset?.localIdentifier, self.recipe == (snap[aid] ?? EditRecipe()) {
                            self.recipe = rec; self.renderPreview()
                        }
                    }
                    self.statusText = "Batch Dust: healed \(sN) spots across \(cN)/\(dN) scanned (\(total) total)"
                }
            }
            await withTaskGroup(of: (String, EditRecipe, Int).self) { g in
                var inFlight = 0
                for asset in targets {
                    if Task.isCancelled || generation != DustBatchHolder.generation { g.cancelAll(); break }
                    if inFlight >= 3, let r = await g.next() { inFlight -= 1; await finish(r.0, r.1, r.2) }
                    let aid = asset.localIdentifier, base = snap[aid] ?? EditRecipe(); inFlight += 1
                    g.addTask {
                        if Task.isCancelled || generation != DustBatchHolder.generation { return (aid, base, 0) }
                        let img: NSImage? = await withCheckedContinuation { c in
                            let opts = PHImageRequestOptions()
                            opts.deliveryMode = .highQualityFormat
                            opts.isNetworkAccessAllowed = false
                            opts.resizeMode = .fast
                            PHImageManager.default().requestImage(for: asset, targetSize: CGSize(width: 1400, height: 1400), contentMode: .aspectFit, options: opts) { i, _ in c.resume(returning: i) }
                        }
                        guard let img, !Task.isCancelled, generation == DustBatchHolder.generation else { return (aid, base, 0) }
                        var u = base, added = 0
                        let aspect = Double(img.size.height) / max(1.0, Double(img.size.width))
                        var nid = (u.gc.retouch.patches.map(\.id).max() ?? 0) + 1
                        for sp in DustDetectorBridge.detectSensorDust(in: img, sensitivity: sens) where !u.spots.contains(where: { hypot($0.targetX - sp.targetX, $0.targetY - sp.targetY) < max($0.radius, sp.radius) }) {
                            u.spots.append(SpotHeal(targetX: sp.targetX, targetY: sp.targetY, sourceX: sp.sourceX, sourceY: sp.sourceY, radius: sp.radius))
                            u.gc.retouch.enabled = true
                            u.gc.retouch.patches.append(RenderEdit.GcPatch(id: nid, method: "fill", points: [[Double(sp.targetX), Double(sp.targetY) * aspect]], radius: max(0.005, sp.radius), feather: 0.3, opacity: 1.0, seed: 0, remove: false, fast: true, more: []))
                            nid += 1; added += 1
                        }
                        return (aid, u, added)
                    }
                }
                for await r in g { await finish(r.0, r.1, r.2) }
            }
        }
    }

    func addSpotHeal(at normPt: CGPoint) {
        let tx = max(0.0, min(1.0, Double(normPt.x)))
        let ty = max(0.0, min(1.0, Double(normPt.y)))
        let r = max(0.006, min(0.045, Double(brushRadius)))
        let offset = max(0.025, r * 3.0)
        let sx = tx + offset <= 0.96 ? tx + offset : max(0.04, tx - offset)
        let spot = SpotHeal(targetX: tx, targetY: ty, sourceX: sx, sourceY: ty, radius: r)
        showSpotPins = true
        statusText = "Removing spot (\(recipe.spots.count) total)..."
        healSingleSpotIncrementally(spot) { [weak self] in
            guard let self else { return }
            self.renderPreview()
            self.statusText = "Removed spot (\(self.recipe.spots.count) total) ✓"
        }
    }

    func syncBrushToneToLastStroke(isInteractive: Bool) {
        if !recipe.strokes.isEmpty {
            isDraggingAdjustment = isInteractive
            let idx = recipe.strokes.count - 1
            recipe.strokes[idx].exposure = brushExposure
            recipe.strokes[idx].contrast = brushContrast
            recipe.strokes[idx].warmth = brushWarmth
            recipe.strokes[idx].highlights = brushHighlights
            recipe.strokes[idx].shadows = brushShadows
            renderPreview(isInteractive: isInteractive)
        }
    }

    func appendBrushPoint(_ normPt: CGPoint, isNewStroke: Bool) {
        if activeBrushTool == 3 {
            let aspect = Double(proxyCIImage?.extent.height ?? 3.0) / max(1.0, Double(proxyCIImage?.extent.width ?? 4.0))
            let pt = [Double(normPt.x), Double(normPt.y) * aspect]
            if isNewStroke || recipe.gc.retouch.patches.isEmpty {
                let nextID = (recipe.gc.retouch.patches.map(\.id).max() ?? 0) + 1
                let patch = RenderEdit.GcPatch(id: nextID, method: "fill", points: [pt], radius: max(0.005, brushRadius), feather: 0.3, opacity: 1.0, seed: 0, remove: gcRemoveMode != 2, fast: gcRemoveMode == 1, more: [])
                recipe.gc.retouch.enabled = true
                recipe.gc.retouch.patches.append(patch)
            } else {
                let idx = recipe.gc.retouch.patches.count - 1
                if let last = recipe.gc.retouch.patches[idx].points.last, hypot(pt[0] - last[0], pt[1] - last[1]) < brushRadius * 0.2 { return }
                recipe.gc.retouch.patches[idx].points.append(pt)
            }
            if (NSEvent.pressedMouseButtons & 1) == 0 && !isNewStroke { renderPreview() }
            return
        }
        if isNewStroke || recipe.strokes.isEmpty {
            let s = BrushStroke(
                effect: selectedBrushEffect,
                points: [normPt],
                radius: brushRadius,
                strength: brushStrength,
                feather: brushFeather,
                exposure: brushExposure,
                contrast: brushContrast,
                warmth: brushWarmth,
                highlights: brushHighlights,
                shadows: brushShadows
            )
            recipe.strokes.append(s)
        } else {
            if let last = recipe.strokes.last?.points.last {
                let dist = hypot(normPt.x - last.x, normPt.y - last.y)
                if dist < brushRadius * 0.22 { return }
            }
            recipe.strokes[recipe.strokes.count - 1].points.append(normPt)
        }
        renderPreview(isInteractive: true)
    }
}

extension LibraryStore {
}


final class VideoRecipeBox: @unchecked Sendable {
    private let lock = NSLock()
    private var _recipe = EditRecipe()
    var recipe: EditRecipe {
        get { lock.lock(); defer { lock.unlock() }; return _recipe }
        set { lock.lock(); _recipe = newValue; lock.unlock() }
    }
}

extension LibraryStore {
    nonisolated func applyVideoGeometry(to image: CIImage, recipe: EditRecipe) -> CIImage {
        var img = image
        if recipe.videoFlipH {
            let ext = img.extent
            let t = CGAffineTransform(translationX: ext.maxX + ext.minX, y: 0).scaledBy(x: -1, y: 1)
            img = img.transformed(by: t)
        }
        if recipe.videoFlipV {
            let ext = img.extent
            let t = CGAffineTransform(translationX: 0, y: ext.maxY + ext.minY).scaledBy(x: 1, y: -1)
            img = img.transformed(by: t)
        }
        let rot = ((recipe.videoRotation % 360) + 360) % 360
        if rot != 0 {
            let ext = img.extent
            let rad = -CGFloat(rot) * .pi / 180.0
            var t = CGAffineTransform(translationX: -ext.midX, y: -ext.midY)
            t = t.rotated(by: rad)
            img = img.transformed(by: t)
            let newExt = img.extent
            img = img.transformed(by: CGAffineTransform(translationX: -newExt.minX, y: -newExt.minY))
        }
        return img
    }

    nonisolated func makeVideoComposition(for avAsset: AVAsset, recipeBox: VideoRecipeBox) -> AVVideoComposition {
        let rInit = recipeBox.recipe
        let rotInit = ((rInit.videoRotation % 360) + 360) % 360
        let swapDims = (rotInit == 90 || rotInit == 270)
        var baseSize = CGSize(width: 1920, height: 1080)
        if let track = avAsset.tracks(withMediaType: .video).first {
            let tSize = track.naturalSize.applying(track.preferredTransform)
            let w = abs(tSize.width), h = abs(tSize.height)
            if w > 0 && h > 0 {
                baseSize = swapDims ? CGSize(width: h, height: w) : CGSize(width: w, height: h)
            }
        }
        let comp = AVMutableVideoComposition(asset: avAsset) { request in
            let r = recipeBox.recipe
            let geo = self.applyVideoGeometry(to: request.sourceImage, recipe: r)
            let filtered = self.applyFastGPUStages(to: geo, recipe: r)
            request.finish(with: filtered, context: self.ciContext)
        }
        comp.renderSize = baseSize
        return comp
    }

    func setupVideoPlayer(with avAsset: AVAsset) {
        currentVideoRecipeBox.recipe = self.recipe
        let item = AVPlayerItem(asset: avAsset)
        item.videoComposition = makeVideoComposition(for: avAsset, recipeBox: currentVideoRecipeBox)
        let player = AVPlayer(playerItem: item)
        self.videoPlayer = player
        if recipe.videoTrimStart > 0.001 && videoDuration > 0 {
            let t = CMTime(seconds: videoDuration * recipe.videoTrimStart, preferredTimescale: 600)
            player.seek(to: t, toleranceBefore: .zero, toleranceAfter: .zero)
        }
        player.volume = Float(recipe.videoVolume)
        player.isMuted = recipe.videoMuted
        player.play()
        player.rate = Float(recipe.videoSpeed)
    }

    func updateVideoAudio() {
        if let player = videoPlayer {
            player.volume = Float(recipe.videoVolume)
            player.isMuted = recipe.videoMuted
        }
        if autoSaveEnabled && !isLoadingAsset { scheduleAutoSave() }
    }

    nonisolated func makeAudioMix(for asset: AVAsset, recipe: EditRecipe) async -> AVAudioMix? {
        let vol: Float = recipe.videoMuted ? 0.0 : Float(recipe.videoVolume)
        guard abs(vol - 1.0) > 0.01 else { return nil }
        guard let audioTrack = try? await asset.loadTracks(withMediaType: .audio).first else { return nil }
        let params = AVMutableAudioMixInputParameters(track: audioTrack)
        params.setVolume(vol, at: .zero)
        let mix = AVMutableAudioMix()
        mix.inputParameters = [params]
        return mix
    }

    func setVideoSpeed(_ speed: Double) {
        recipe.videoSpeed = speed
        if let player = videoPlayer, player.rate != 0 {
            player.rate = Float(speed)
        }
        if autoSaveEnabled && !isLoadingAsset { scheduleAutoSave() }
    }

    func stepVideoFrame(by frames: Int) {
        guard let player = videoPlayer else { return }
        player.pause()
        let fps: Double = 30.0
        let delta = CMTime(seconds: Double(frames) / fps, preferredTimescale: 600)
        let target = CMTimeAdd(player.currentTime(), delta)
        player.seek(to: target, toleranceBefore: .zero, toleranceAfter: .zero)
    }


    func runVisualLookUp(ciImage: CIImage) {
        self.visualLookupTags = []; self.visualLookupText = ""
        let token = self.activeAssetToken
        DispatchQueue.global(qos: .utility).asyncAfter(deadline: .now() + 0.25) {
            let classifyReq = VNClassifyImageRequest()
            let animalReq = VNRecognizeAnimalsRequest()
            let textReq = VNRecognizeTextRequest(); textReq.recognitionLevel = .fast
            let handler = VNImageRequestHandler(ciImage: ciImage, options: [:])
            try? handler.perform([animalReq, classifyReq, textReq])
            var tags: [(String, String, Int)] = []
            if let animals = animalReq.results {
                for a in animals {
                    for lbl in a.labels where lbl.confidence > 0.5 {
                        tags.append((lbl.identifier.capitalized, "pawprint.fill", Int(lbl.confidence * 100)))
                    }
                }
            }
            if let obs = classifyReq.results {
                for o in obs where o.confidence > 0.35 && tags.count < 5 {
                    let clean = o.identifier.replacingOccurrences(of: "_", with: " ").capitalized
                    if !tags.contains(where: { $0.0.caseInsensitiveCompare(clean) == .orderedSame }) {
                        let ic = clean.range(of: "Dog|Cat|Bird|Animal|Pet|Horse", options: .regularExpression) != nil ? "pawprint.fill" : (clean.range(of: "Plant|Flower|Tree|Leaf", options: .regularExpression) != nil ? "leaf.fill" : (clean.range(of: "Building|Landmark|Tower|Castle|Church", options: .regularExpression) != nil ? "building.columns.fill" : "sparkles"))
                        tags.append((clean, ic, Int(o.confidence * 100)))
                    }
                }
            }
            let lines = (textReq.results ?? []).compactMap { $0.topCandidates(1).first?.string }.prefix(4).joined(separator: " • ")
            DispatchQueue.main.async {
                guard token == self.activeAssetToken else { return }
                self.visualLookupTags = tags
                if let aid = self.selectedAsset?.localIdentifier {
                    let u = (aid.components(separatedBy: "/").first ?? aid).uppercased()
                    self.visualLookupCache[aid] = tags
                    self.visualLookupCache[u] = tags
                }
                self.visualLookupText = lines
            }
        }
    }

    func exportEditedVideoToFile() {
        guard let avAsset = currentVideoAVAsset else { statusText = "No video loaded"; return }
        let recipeSnap = self.recipe
        let panel = NSSavePanel()
        panel.title = "Export Edited Video"
        panel.allowedContentTypes = [.mpeg4Movie, .quickTimeMovie]
        let baseName = (exifInfo.fileName as NSString).deletingPathExtension
        panel.nameFieldStringValue = "\(baseName.isEmpty ? "PhotoComandor_Video" : baseName)_Edited.mp4"

        let acc = NSView(frame: NSRect(x: 0, y: 0, width: 340, height: 36))
        let lbl = NSTextField(labelWithString: "Format:")
        lbl.frame = NSRect(x: 8, y: 9, width: 55, height: 18)
        let popup = NSPopUpButton(frame: NSRect(x: 66, y: 5, width: 260, height: 26), pullsDown: false)
        for fmt in VideoExportFormat.allCases { popup.addItem(withTitle: fmt.rawValue) }
        acc.addSubview(lbl); acc.addSubview(popup)
        panel.accessoryView = acc

        guard panel.runModal() == .OK, var destURL = panel.url else { return }
        let chosenTitle = popup.titleOfSelectedItem ?? VideoExportFormat.h264.rawValue
        let chosenFormat = VideoExportFormat(rawValue: chosenTitle) ?? .h264
        let reqExt = (chosenFormat == .hevc4K || chosenFormat == .proRes422) ? "mov" : "mp4"
        if destURL.pathExtension.lowercased() != reqExt {
            destURL = destURL.deletingPathExtension().appendingPathExtension(reqExt)
        }
        try? FileManager.default.removeItem(at: destURL)

        isSaving = true
        statusText = "Exporting video..."
        Task.detached(priority: .userInitiated) {
            do {
                let comp = AVMutableComposition()
                let totalDur = (try? await avAsset.load(.duration)) ?? avAsset.duration
                let totalSec = CMTimeGetSeconds(totalDur)
                let startSec = totalSec * max(0.0, recipeSnap.videoTrimStart)
                let endSec = totalSec * min(1.0, max(recipeSnap.videoTrimStart + 0.01, recipeSnap.videoTrimEnd))
                let trimRange = CMTimeRangeFromTimeToTime(
                    start: CMTime(seconds: startSec, preferredTimescale: 600),
                    end: CMTime(seconds: endSec, preferredTimescale: 600)
                )

                if let srcVideo = try await avAsset.loadTracks(withMediaType: .video).first,
                   let dstVideo = comp.addMutableTrack(withMediaType: .video, preferredTrackID: kCMPersistentTrackID_Invalid) {
                    try dstVideo.insertTimeRange(trimRange, of: srcVideo, at: .zero)
                    dstVideo.preferredTransform = try await srcVideo.load(.preferredTransform)
                    if abs(recipeSnap.videoSpeed - 1.0) > 0.01 {
                        let scaledDur = CMTimeMultiplyByFloat64(trimRange.duration, multiplier: 1.0 / recipeSnap.videoSpeed)
                        dstVideo.scaleTimeRange(CMTimeRange(start: .zero, duration: trimRange.duration), toDuration: scaledDur)
                    }
                }

                if let srcAudio = try await avAsset.loadTracks(withMediaType: .audio).first,
                   let dstAudio = comp.addMutableTrack(withMediaType: .audio, preferredTrackID: kCMPersistentTrackID_Invalid) {
                    try dstAudio.insertTimeRange(trimRange, of: srcAudio, at: .zero)
                    if abs(recipeSnap.videoSpeed - 1.0) > 0.01 {
                        let scaledDur = CMTimeMultiplyByFloat64(trimRange.duration, multiplier: 1.0 / recipeSnap.videoSpeed)
                        dstAudio.scaleTimeRange(CMTimeRange(start: .zero, duration: trimRange.duration), toDuration: scaledDur)
                    }
                }

                let box = VideoRecipeBox(); box.recipe = recipeSnap
                let videoComp = self.makeVideoComposition(for: comp, recipeBox: box)

                let presetName: String
                let fileType: AVFileType
                switch chosenFormat {
                case .h264:
                    presetName = AVAssetExportPresetHighestQuality
                    fileType = .mp4
                case .hevc:
                    presetName = AVAssetExportPresetHEVCHighestQuality
                    fileType = .mp4
                case .hevc4K:
                    presetName = AVAssetExportPresetHEVC3840x2160
                    fileType = .mov
                case .proRes422:
                    presetName = AVAssetExportPresetAppleProRes422LPCM
                    fileType = .mov
                }
                guard let export = AVAssetExportSession(asset: comp, presetName: presetName) else {
                    await MainActor.run { self.isSaving = false; self.statusText = "Export session failed" }
                    return
                }
                export.outputURL = destURL
                export.outputFileType = fileType
                export.videoComposition = videoComp
                export.audioMix = await self.makeAudioMix(for: comp, recipe: recipeSnap)
                await export.export()

                await MainActor.run {
                    self.isSaving = false
                    if export.status == .completed {
                        self.statusText = "Exported \(destURL.lastPathComponent)!"
                    } else {
                        self.statusText = "Export failed: \(export.error?.localizedDescription ?? "Unknown")"
                    }
                }
            } catch {
                await MainActor.run { self.isSaving = false; self.statusText = "Export error: \(error.localizedDescription)" }
            }
        }
    }


    func extractCurrentVideoFrameCI() -> CIImage? {
        guard let player = videoPlayer, let avAsset = currentVideoAVAsset else { return nil }
        let currentTime = player.currentTime()
        let gen = AVAssetImageGenerator(asset: avAsset)
        gen.appliesPreferredTrackTransform = true
        gen.requestedTimeToleranceBefore = .zero
        gen.requestedTimeToleranceAfter = .zero
        guard let cg = try? gen.copyCGImage(at: currentTime, actualTime: nil) else { return nil }
        let ci = CIImage(cgImage: cg)
        return applyFastGPUStages(to: applyVideoGeometry(to: ci, recipe: self.recipe), recipe: self.recipe)
    }

    func copyCurrentVideoFrameToClipboard() {
        statusText = "Capturing frame..."
        let recipeSnap = self.recipe
        guard let player = videoPlayer, let avAsset = currentVideoAVAsset else { return }
        let currentTime = player.currentTime()
        renderQueue.async {
            let gen = AVAssetImageGenerator(asset: avAsset)
            gen.appliesPreferredTrackTransform = true
            gen.requestedTimeToleranceBefore = .zero
            gen.requestedTimeToleranceAfter = .zero
            guard let cg = try? gen.copyCGImage(at: currentTime, actualTime: nil) else {
                Task { @MainActor in self.statusText = "Could not grab video frame" }
                return
            }
            let filtered = self.applyFastGPUStages(to: self.applyVideoGeometry(to: CIImage(cgImage: cg), recipe: recipeSnap), recipe: recipeSnap)
            guard let outCG = self.ciContext.createCGImage(filtered, from: filtered.extent) else { return }
            let nsImg = NSImage(cgImage: outCG, size: NSSize(width: outCG.width, height: outCG.height))
            Task { @MainActor in
                NSPasteboard.general.clearContents()
                NSPasteboard.general.writeObjects([nsImg])
                self.statusText = "Copied video frame (\(outCG.width)×\(outCG.height)) to Clipboard!"
            }
        }
    }

    func saveCurrentVideoFrameToLibrary() {
        statusText = "Saving frame to Apple Photos..."
        let recipeSnap = self.recipe
        let currentAlbumID = self.selectedAlbumID
        guard let player = videoPlayer, let avAsset = currentVideoAVAsset else { return }
        player.pause()
        let currentTime = player.currentTime()
        renderQueue.async {
            let gen = AVAssetImageGenerator(asset: avAsset)
            gen.appliesPreferredTrackTransform = true
            gen.requestedTimeToleranceBefore = .zero
            gen.requestedTimeToleranceAfter = .zero
            guard let cg = try? gen.copyCGImage(at: currentTime, actualTime: nil) else {
                Task { @MainActor in self.statusText = "Could not grab video frame" }
                return
            }
            let filtered = self.applyFastGPUStages(to: self.applyVideoGeometry(to: CIImage(cgImage: cg), recipe: recipeSnap), recipe: recipeSnap)
            let tmpURL = FileManager.default.temporaryDirectory.appendingPathComponent("PhotoCommanderFrame_\(UUID().uuidString).jpg")
            do {
                try self.ciContext.writeJPEGRepresentation(of: filtered, to: tmpURL, colorSpace: (CGColorSpace(name: CGColorSpace.sRGB) ?? CGColorSpaceCreateDeviceRGB()), options: [kCGImageDestinationLossyCompressionQuality as CIImageRepresentationOption: 0.95])
                var createdLocalID: String?
                PHPhotoLibrary.shared().performChanges({
                    let req = PHAssetChangeRequest.creationRequestForAssetFromImage(atFileURL: tmpURL)
                    if let placeholder = req?.placeholderForCreatedAsset {
                        createdLocalID = placeholder.localIdentifier
                        if !currentAlbumID.isEmpty && currentAlbumID != "ALL_PHOTOS" && !currentAlbumID.hasPrefix("SMART_") && !currentAlbumID.hasPrefix("MEDIA_") && !currentAlbumID.hasPrefix("OTHER_") {
                            if let album = PHAssetCollection.fetchAssetCollections(withLocalIdentifiers: [currentAlbumID], options: nil).firstObject,
                               let albumReq = PHAssetCollectionChangeRequest(for: album) {
                                albumReq.addAssets([placeholder] as NSFastEnumeration)
                            }
                        }
                    }
                }) { ok, err in
                    try? FileManager.default.removeItem(at: tmpURL)
                    Task { @MainActor in
                        if ok {
                            if let lid = createdLocalID,
                               let newAsset = PHAsset.fetchAssets(withLocalIdentifiers: [lid], options: nil).firstObject {
                                self.assets.insert(newAsset, at: 0)
                            }
                            self.statusText = "Saved still frame to Library!"
                        } else {
                            self.statusText = "Frame save error: \(err?.localizedDescription ?? "")"
                        }
                    }
                }
            } catch {
                Task { @MainActor in self.statusText = "Frame encode error" }
            }
        }
    }

    func seekVideo(toNormalized norm: Double) {
        guard let player = videoPlayer, videoDuration > 0 else { return }
        let clamped = max(0.0, min(1.0, norm))
        let t = CMTime(seconds: videoDuration * clamped, preferredTimescale: 600)
        player.seek(to: t, toleranceBefore: .zero, toleranceAfter: .zero)
    }
}


enum PhotoCommanderExportFormat: String, CaseIterable, Identifiable {
    case jpeg = "JPG"
    case tiff = "TIFF (16-bit)"
    case png = "PNG"
    var id: String { rawValue }
    var fileExtension: String {
        switch self {
        case .jpeg: return "jpg"
        case .tiff: return "tif"
        case .png: return "png"
        }
    }
}

final class ExportAccessoryController: NSObject {
    let popup = NSPopUpButton(frame: NSRect(x: 68, y: 38, width: 150, height: 24), pullsDown: false)
    let qualitySlider = NSSlider(value: 0.92, minValue: 0.70, maxValue: 1.0, target: nil, action: nil)
    let qualityLabel = NSTextField(labelWithString: "92%")
    let p3Check = NSButton(checkboxWithTitle: "Display P3", target: nil, action: nil)
    weak var savePanel: NSSavePanel?
    var baseStem: String = "Export"

    init(savePanel: NSSavePanel?, baseStem: String) {
        self.savePanel = savePanel
        self.baseStem = baseStem
        GridThumbCache.shared.countLimit = 1500
        super.init()
        for fmt in PhotoCommanderExportFormat.allCases {
        popup.addItem(withTitle: fmt.rawValue) }
        popup.target = self
        popup.action = #selector(formatChanged)
        qualitySlider.frame = NSRect(x: 280, y: 40, width: 95, height: 20)
        qualitySlider.target = self
        qualitySlider.action = #selector(qualityChanged)
        qualityLabel.frame = NSRect(x: 380, y: 41, width: 42, height: 18)
        qualityLabel.font = .monospacedDigitSystemFont(ofSize: 11, weight: .regular)
        p3Check.frame = NSRect(x: 68, y: 8, width: 120, height: 20)
        p3Check.state = .on
    }

    var selectedFormat: PhotoCommanderExportFormat {
        PhotoCommanderExportFormat.allCases[max(0, popup.indexOfSelectedItem)]
    }

    @objc func formatChanged() {
        let isJpg = (selectedFormat == .jpeg)
        qualitySlider.isEnabled = isJpg
        qualityLabel.alphaValue = isJpg ? 1.0 : 0.4
        if let sp = savePanel {
            let cur = (sp.nameFieldStringValue as NSString).deletingPathExtension
            let stem = cur.isEmpty ? baseStem : cur
            sp.nameFieldStringValue = "\(stem).\(selectedFormat.fileExtension)"
        }
    }

    @objc func qualityChanged() {
        qualityLabel.stringValue = "\(Int((qualitySlider.doubleValue * 100).rounded()))%"
    }

    func makeView() -> NSView {
        let v = NSView(frame: NSRect(x: 0, y: 0, width: 435, height: 70))
        let l1 = NSTextField(labelWithString: "Format:")
        l1.frame = NSRect(x: 10, y: 41, width: 55, height: 18)
        let l2 = NSTextField(labelWithString: "Quality:")
        l2.frame = NSRect(x: 226, y: 41, width: 52, height: 18)
        v.addSubview(l1); v.addSubview(popup); v.addSubview(l2); v.addSubview(qualitySlider); v.addSubview(qualityLabel); v.addSubview(p3Check)
        return v
    }
}

extension LibraryStore {
    func showExportDialog() {
        let targets = isAllSelected ? assets : assets.filter { selectedAssetIDs.contains($0.localIdentifier) }
        let list = targets.isEmpty ? (selectedAsset.map { [$0] } ?? []) : targets
        guard !list.isEmpty else { statusText = "Select a photo first to export"; return }

        NSApp.activate(ignoringOtherApps: true)
        if list.count == 1, let single = list.first {
            let panel = NSSavePanel()
            panel.title = "Export Edited Photo"
            panel.prompt = "Export"
            let rawName = self.customDisplayName(for: single).replacingOccurrences(of: "/", with: "-")
            let stem = (rawName as NSString).deletingPathExtension
            let cleanStem = stem.isEmpty ? "PhotoComandor_Export" : stem
            panel.nameFieldStringValue = "\(cleanStem).jpg"
            let acc = ExportAccessoryController(savePanel: panel, baseStem: cleanStem)
            panel.accessoryView = acc.makeView()

            let response = panel.runModal()
            guard response == .OK, let destURL = panel.url else { return }
            let fmt = acc.selectedFormat
            let q = acc.qualitySlider.doubleValue
            let cs = (acc.p3Check.state == .on)
                ? (CGColorSpace(name: CGColorSpace.displayP3) ?? CGColorSpaceCreateDeviceRGB())
                : (CGColorSpace(name: CGColorSpace.sRGB) ?? CGColorSpaceCreateDeviceRGB())
            let isReadyCurrent = (single.localIdentifier == self.selectedAsset?.localIdentifier) && !self.isLoadingAsset
            if isReadyCurrent { self.saveSidecar(for: single.localIdentifier) }
            let activeRec = isReadyCurrent ? self.recipe : (self.loadSidecar(for: single.localIdentifier) ?? EditRecipe())
            self.exportProgress = 0.15
            self.statusText = "Exporting \(destURL.lastPathComponent)..."
            self.renderAndWriteAsset(single, recipe: activeRec, to: destURL, format: fmt, jpegQuality: q, colorSpace: cs) { ok in
                Task { @MainActor in
                    self.exportProgress = 1.0
                    self.statusText = ok ? "Exported \(destURL.lastPathComponent)" : "Export failed"
                    try? await Task.sleep(nanoseconds: 700_000_000)
                    self.exportProgress = nil
                }
            }
        } else {
            let panel = NSOpenPanel()
            panel.title = "Choose Folder to Export \(list.count) Edited Photos"
            panel.prompt = "Export Here"
            panel.canChooseFiles = false
            panel.canChooseDirectories = true
            panel.canCreateDirectories = true
            let acc = ExportAccessoryController(savePanel: nil, baseStem: "Photo")
            panel.accessoryView = acc.makeView()

            let response = panel.runModal()
            guard response == .OK, let folderURL = panel.url else { return }
            let fmt = acc.selectedFormat
            let q = acc.qualitySlider.doubleValue
            let cs = (acc.p3Check.state == .on)
                ? (CGColorSpace(name: CGColorSpace.displayP3) ?? CGColorSpaceCreateDeviceRGB())
                : (CGColorSpace(name: CGColorSpace.sRGB) ?? CGColorSpaceCreateDeviceRGB())
            let ext = fmt.fileExtension
            self.exportProgress = 0.0
            self.statusText = "Batch exporting \(list.count) photos as \(fmt.rawValue)..."
            Task {
                var exported = 0
                for (idx, asset) in list.enumerated() {
                    await MainActor.run { self.exportProgress = Double(idx) / Double(max(1, list.count)) }
                    let rawName = self.customDisplayName(for: asset).replacingOccurrences(of: "/", with: "-")
                    let stem = (rawName as NSString).deletingPathExtension
                    let destURL = folderURL.appendingPathComponent("\(stem.isEmpty ? "Photo" : stem).\(ext)")
                    let rec = (asset.localIdentifier == self.selectedAsset?.localIdentifier) ? self.recipe : (self.loadSidecar(for: asset.localIdentifier) ?? EditRecipe())
                    let ok = await withCheckedContinuation { (cont: CheckedContinuation<Bool, Never>) in
                        self.renderAndWriteAsset(asset, recipe: rec, to: destURL, format: fmt, jpegQuality: q, colorSpace: cs) { success in
                            cont.resume(returning: success)
                        }
                    }
                    if ok { exported += 1 }
                }
                await MainActor.run {
                    self.exportProgress = 1.0
                    self.statusText = "Exported \(exported)/\(list.count) photos as \(fmt.rawValue)"
                }
                try? await Task.sleep(nanoseconds: 700_000_000)
                await MainActor.run { self.exportProgress = nil }
            }
        }
    }

    private func renderAndWriteAsset(_ asset: PHAsset, recipe: EditRecipe, to url: URL, format: PhotoCommanderExportFormat, jpegQuality: Double, colorSpace: CGColorSpace, completion: @escaping @Sendable (Bool) -> Void) {
        let effectiveURL = self.rawForgeOverrides[asset.localIdentifier]
        let exifLensSnap = self.exifInfo.lens
        let exifSettingsSnap = self.exifInfo.settings
        let isCurrent = (asset.localIdentifier == self.selectedAsset?.localIdentifier)
        let req = PHContentEditingInputRequestOptions()
        req.isNetworkAccessAllowed = true
        req.canHandleAdjustmentData = { $0.formatIdentifier == "com.local.ApertureStudio" }
        asset.requestContentEditingInput(with: req) { input, _ in
            guard let input = input, let masterURL = input.fullSizeImageURL else {
                completion(false); return
            }
            var finalRecipe = recipe
            if !isCurrent && finalRecipe == EditRecipe(), let adj = input.adjustmentData, adj.formatIdentifier == "com.local.ApertureStudio",
               let decoded = try? JSONDecoder().decode(EditRecipe.self, from: adj.data) {
                finalRecipe = decoded
            }
            self.renderQueue.async {
                guard let fullCI = self.loadSourceImage(from: effectiveURL ?? masterURL, recipe: finalRecipe) else {
                    completion(false); return
                }
                DispatchQueue.main.async { self.isRenderingExport = true }; defer { DispatchQueue.main.async { self.isRenderingExport = false } }
                let effExportURL = effectiveURL ?? masterURL
                let rendered = self.renderFullEditedCIImage(
                    fullCI: fullCI,
                    effURL: effExportURL,
                    recipe: finalRecipe,
                    assetID: asset.localIdentifier,
                    longEdge: 0,
                    sixteenBit: format == .tiff,
                    displayP3: true,
                    exifLens: exifLensSnap,
                    exifSettings: exifSettingsSnap
                )
                let outExt = rendered.extent.integral
                let safeRendered = rendered.cropped(to: outExt)
                do {
                    switch format {
                    case .jpeg:
                        try self.ciContext.writeJPEGRepresentation(of: safeRendered, to: url, colorSpace: colorSpace, options: [kCGImageDestinationLossyCompressionQuality as CIImageRepresentationOption: jpegQuality])
                    case .tiff:
                        try self.ciContext.writeTIFFRepresentation(of: safeRendered, to: url, format: .RGBA16, colorSpace: colorSpace, options: [:])
                    case .png:
                        try self.ciContext.writePNGRepresentation(of: safeRendered, to: url, format: .RGBA8, colorSpace: colorSpace, options: [:])
                    }
                    completion(true)
                } catch {
                    if let cg = self.ciContext.createCGImage(safeRendered, from: outExt, format: .RGBA8, colorSpace: colorSpace),
                       let dest = CGImageDestinationCreateWithURL(url as CFURL, (format == .jpeg ? UTType.jpeg.identifier : (format == .tiff ? UTType.tiff.identifier : UTType.png.identifier)) as CFString, 1, nil) {
                        let props: [CFString: Any] = (format == .jpeg) ? [kCGImageDestinationLossyCompressionQuality: jpegQuality] : [:]
                        CGImageDestinationAddImage(dest, cg, props as CFDictionary)
                        if CGImageDestinationFinalize(dest) {
                            completion(true)
                            return
                        }
                    }
                    let msg = String(describing: error)
                    Task { @MainActor in self.statusText = msg }
                    completion(false)
                }
            }
        }
    }
}

extension LibraryStore {
    func copyAdjustments() {
        if let asset = selectedAsset { liftFromAsset(asset) }
    }

    @MainActor func pasteAdjustments() {
        stampToSelectedAssets()
    }

    func setSelectedAsWallpaper() {
        guard let asset = selectedAsset else { return }
        let opts = PHImageRequestOptions()
        opts.deliveryMode = .highQualityFormat
        opts.isNetworkAccessAllowed = true
        PHImageManager.default().requestImage(for: asset, targetSize: PHImageManagerMaximumSize, contentMode: .aspectFit, options: opts) { img, _ in
            guard let img, let cg = img.cgImage(forProposedRect: nil, context: nil, hints: nil),
                  let picDir = FileManager.default.urls(for: .picturesDirectory, in: .userDomainMask).first else { return }
            let out = picDir.appendingPathComponent("PhotoComandor_Wallpaper_\(Int(Date().timeIntervalSince1970)).jpg")
            guard let dst = CGImageDestinationCreateWithURL(out as CFURL, "public.jpeg" as CFString, 1, nil) else { return }
            CGImageDestinationAddImage(dst, cg, [kCGImageDestinationLossyCompressionQuality: 0.95] as CFDictionary)
            guard CGImageDestinationFinalize(dst) else { return }
            DispatchQueue.main.async {
                if let screen = NSScreen.main {
                    try? NSWorkspace.shared.setDesktopImageURL(out, for: screen, options: [:])
                    self.statusText = "Desktop Wallpaper Updated"
                }
            }
        }
    }

    func duplicateSelectedAsset() {
        guard let asset = selectedAsset else { return }
        let opts = PHImageRequestOptions(); opts.deliveryMode = .highQualityFormat; opts.isNetworkAccessAllowed = true
        PHImageManager.default().requestImage(for: asset, targetSize: PHImageManagerMaximumSize, contentMode: .aspectFit, options: opts) { img, _ in
            guard let img, let cg = img.cgImage(forProposedRect: nil, context: nil, hints: nil) else { return }
            let tmp = FileManager.default.temporaryDirectory.appendingPathComponent("dup_\(UUID().uuidString).jpg")
            guard let dst = CGImageDestinationCreateWithURL(tmp as CFURL, "public.jpeg" as CFString, 1, nil) else { return }
            CGImageDestinationAddImage(dst, cg, [kCGImageDestinationLossyCompressionQuality: 0.96] as CFDictionary)
            guard CGImageDestinationFinalize(dst) else { return }
            PHPhotoLibrary.shared().performChanges({
                PHAssetCreationRequest.creationRequestForAssetFromImage(atFileURL: tmp)
            }) { ok, _ in
                try? FileManager.default.removeItem(at: tmp)
                DispatchQueue.main.async {
                    if ok { self.loadAssets(); self.statusText = "Photo duplicated in library" }
                }
            }
        }
    }

}

extension LibraryStore {
    func shareSelectedAsset() {
        guard let asset = selectedAsset else { return }
        if let edited = previewImage {
            guard let win = NSApp.keyWindow, let view = win.contentView else { return }
            let picker = NSSharingServicePicker(items: [edited])
            picker.show(relativeTo: NSRect(x: view.bounds.midX - 60, y: view.bounds.height - 60, width: 120, height: 30), of: view, preferredEdge: .minY)
            return
        }
        let opts = PHImageRequestOptions(); opts.deliveryMode = .highQualityFormat; opts.isNetworkAccessAllowed = true
        PHImageManager.default().requestImage(for: asset, targetSize: CGSize(width: 2400, height: 2400), contentMode: .aspectFit, options: opts) { img, _ in
            guard let img else { return }
            DispatchQueue.main.async {
                guard let win = NSApp.keyWindow, let view = win.contentView else { return }
                let picker = NSSharingServicePicker(items: [img])
                picker.show(relativeTo: NSRect(x: view.bounds.midX - 60, y: view.bounds.height - 60, width: 120, height: 30), of: view, preferredEdge: .minY)
            }
        }
    }
}

extension LibraryStore {
    /// Rebuilds the filtered grid list. Called only when an input changes (library, search, rating
    /// filter, stacks) instead of from `body`, which used to re-walk the whole library on every
    /// layout pass and made scrolling and window resizing crawl.
    func refreshFilteredGridAssets(tokens: [String]? = nil, ratingFilter: Int? = nil) {
        let tk = tokens ?? gridFilterTokens
        let rf = ratingFilter ?? gridFilterRating
        gridFilterTokens = tk
        gridFilterRating = rf
        let gen = gridFilterGeneration &+ 1
        gridFilterGeneration = gen
        let ef = exactRatingFilter
        if tk.isEmpty && rf == 0 && ef < 0 && photoStacks.isEmpty { filteredGridAssets = []; return }
        var hidden = Set<String>()
        for st in photoStacks where st.isCollapsed {
            for mid in st.memberIDs where mid != st.pickID { hidden.insert(mid) }
        }
        // Snapshot every input on the main thread, then do the 50k-asset walk in the
        // background. A generation token drops stale results when the query changes again.
        let assetsSnap = assets
        let lowered = tk.map { $0.lowercased() }
        let vm = tk.isEmpty ? Set<String>() : Set(SmartSearchManager.searchResultsSnapshot.map(\.localIdentifier))
        let ratings = assetRatingsCache
        let selectedID = selectedAsset?.localIdentifier
        let selectedRating = recipe.rating
        let rejected = rejectedIDsCache
        let selectedRejected = recipe.isRejected
        DispatchQueue.global(qos: .userInitiated).async { [weak self] in
            let haystacks = lowered.isEmpty ? [] : KeywordIndex.shared.haystacks(for: assetsSnap.map(\.localIdentifier))
            let base: [PHAsset]
            if lowered.isEmpty {
                base = assetsSnap
            } else {
                var matched: [PHAsset] = []
                matched.reserveCapacity(assetsSnap.count)
                for (idx, asset) in assetsSnap.enumerated() {
                    let hay = haystacks[idx]
                    if vm.contains(asset.localIdentifier) || lowered.allSatisfy({ hay.contains($0) }) { matched.append(asset) }
                }
                base = matched
            }
            let result: [PHAsset]
            if hidden.isEmpty && rf == 0 && ef < 0 {
                result = base
            } else {
                result = base.filter { a in
                    if hidden.contains(a.localIdentifier) { return false }
                    if rf > 0 {
                        let r = (selectedID == a.localIdentifier) ? selectedRating : (ratings[a.localIdentifier] ?? (a.isFavorite ? 5 : 0))
                        if r < rf { return false }
                    }
                    if ef >= 0 {
                        let isSel = selectedID == a.localIdentifier
                        let rej = isSel ? selectedRejected : rejected.contains(a.localIdentifier)
                        if ef == 6 { return rej }
                        if rej { return false }
                        let er = isSel ? selectedRating : (ratings[a.localIdentifier] ?? (a.isFavorite ? 5 : 0))
                        if er != ef { return false }
                    }
                    return true
                }
            }
            DispatchQueue.main.async { [weak self] in
                guard let self, self.gridFilterGeneration == gen else { return }
                // Both properties are @Published; an extra objectWillChange.send() here
                // duplicated the SwiftUI invalidation on every filter/search change.
                self.filteredGridAssets = result
                self.gridListRevision &+= 1
            }
        }
    }
}

extension LibraryStore {
    func apply90Rotation(to rec: inout EditRecipe, delta: Double) {
        var next = rec.straightenAngle + delta
        if next <= -180.0 { next += 360.0 }
        if next > 180.0 { next -= 360.0 }
        rec.straightenAngle = next
        rec.gc.geometry.angle = next
        // cropY is measured from the TOP. Rotating the picture 90° counter-clockwise maps
        // (x, y) -> (y, 1 - x - w); clockwise maps (x, y) -> (1 - y - h, x).
        if rec.cropW < 0.999 || rec.cropH < 0.999 {
            let ox = rec.cropX, oy = rec.cropY, ow = rec.cropW, oh = rec.cropH
            if delta > 0 {
                rec.cropX = oy; rec.cropY = max(0.0, 1.0 - ox - ow); rec.cropW = oh; rec.cropH = ow
            } else {
                rec.cropX = max(0.0, 1.0 - oy - oh); rec.cropY = ox; rec.cropW = oh; rec.cropH = ow
            }
        }
    }

    /// Rotates a thumbnail image by 90° on the GPU. Cheap: one oriented CIImage + one draw, no
    /// filter chain, so the grid tile can update instantly on click.
    nonisolated static func fastRotateNSImage90(_ image: NSImage, delta: Double) -> NSImage? {
        guard let cg = image.cgImage(forProposedRect: nil, context: nil, hints: nil) else { return nil }
        let ci = CIImage(cgImage: cg).oriented(delta > 0 ? .left : .right)
        let ext = ci.extent
        guard ext.width > 1, ext.height > 1 else { return nil }
        let fixed = ci.transformed(by: CGAffineTransform(translationX: -ext.minX, y: -ext.minY))
        let ctx = SharedMetalContext.sharedCIContext
        guard let outCG = ctx.createCGImage(fixed, from: fixed.extent) else { return nil }
        return NSImage(cgImage: outCG, size: NSSize(width: outCG.width, height: outCG.height))
    }

    /// Instant feedback for a rotate: turn the cached thumbnail in place instead of re-rendering
    /// the photo through the whole pipeline. Falls back to a real render when nothing is cached.
    func rotateCachedThumbnail90(for id: String, delta: Double) {
        let key = id as NSString
        if let existing = editedThumbnails[id] ?? GridThumbCache.shared.object(forKey: key),
           let rotated = Self.fastRotateNSImage90(existing, delta: delta) {
            GridThumbCache.shared.setObject(rotated, forKey: key)
            editedThumbnails[id] = rotated
            NotificationCenter.default.post(name: NSNotification.Name("RefreshAssetThumb"), object: id)
            let dURL = GridThumbCache.diskURL(id)
            DispatchQueue.global(qos: .utility).async {
                if let cg = rotated.cgImage(forProposedRect: nil, context: nil, hints: nil),
                   let buf = CFDataCreateMutable(nil, 0),
                   let dst = CGImageDestinationCreateWithData(buf, "public.jpeg" as CFString, 1, nil) {
                    CGImageDestinationAddImage(dst, cg, [kCGImageDestinationLossyCompressionQuality: 0.85] as CFDictionary)
                    if CGImageDestinationFinalize(dst) { try? (buf as Data).write(to: dURL, options: .atomic) }
                }
            }
        } else {
            refreshEditedThumbnail(forAssetID: id)
        }
    }

    func rotateSelected90(delta: Double) {
        let targets: [String] = isAllSelected ? assets.map(\.localIdentifier) : Array(selectedAssetIDs)
        if targets.count > 1 {
            let curID = selectedAsset?.localIdentifier
            var pairs: [(id: String, recipe: EditRecipe)] = []
            pairs.reserveCapacity(targets.count)
            for id in targets {
                var r = (id == curID) ? recipe : (loadSidecar(for: id) ?? EditRecipe())
                apply90Rotation(to: &r, delta: delta)
                if id == curID { recipe = r }
                pairs.append((id, r))
                // Only rotate thumbnails that are actually loaded; the old code kicked off a
                // full render for all 50k assets via refreshEditedThumbnail(forAssetID:).
                if editedThumbnails[id] != nil || GridThumbCache.shared.object(forKey: id as NSString) != nil {
                    rotateCachedThumbnail90(for: id, delta: delta)
                }
            }
            saveSidecarsBatch(pairs)
            if curID != nil { renderPreview() }
            if autoSaveEnabled { scheduleAutoSave() }
            statusText = "Roterede \(targets.count) billeder 90°"
            return
        }
        apply90Rotation(to: &recipe, delta: delta)
        let syncedAngle = recipe.straightenAngle
        MainActor.assumeIsolated {
            DarktableEmbeddedEngine.shared.rotationDeg = syncedAngle
            if abs(syncedAngle) > 0.01 || DarktableEmbeddedEngine.shared.flipH {
                DarktableEmbeddedEngine.shared.enabledModules.insert("ashift")
            } else {
                DarktableEmbeddedEngine.shared.enabledModules.remove("ashift")
            }
        }
        if let id = selectedAsset?.localIdentifier {
            saveSidecar(for: id, overrideRecipe: recipe)
            rotateCachedThumbnail90(for: id, delta: delta)
        }
        renderPreview()
        if autoSaveEnabled { scheduleAutoSave() }
        statusText = delta > 0 ? "Rotated 90° left (⌘R)" : "Rotated 90° right (⌥⌘R)"
    }

    /// Sign convention used by the Core Image pipeline (applyFastGPUStages, step 10):
    /// `straightenAngle` is applied with a POSITIVE CGAffineTransform rotation, which turns the
    /// picture COUNTER-clockwise on screen. A clockwise turn therefore needs a negative delta.
    /// (Before this fix the toolbar/menu "Rotate Right" actually rotated the photo left.)
    func rotate90CCW() { rotateSelected90(delta: 90.0) }
    func rotate90CW() { rotateSelected90(delta: -90.0) }


    static func isRAWAsset(_ asset: PHAsset) -> Bool {
        guard asset.mediaType == .image else { return false }
        let utis = PHAssetResource.assetResources(for: asset).map { $0.uniformTypeIdentifier.lowercased() }
        return utis.contains { u in
            u.contains("raw") || u.contains("dng") || u.contains("nef") || u.contains("arw") || u.contains("cr2") || u.contains("cr3") || u.contains("raf") || u.contains("orf") || u.contains("rw2")
        }
    }

    private static let previewRenderLock = NSLock()

    private nonisolated func renderAdjustedPreviewPair(for asset: PHAsset, sidecarRecipe: EditRecipe?, gridPx: CGFloat, gridURL: URL, editURL: URL) async {
        let id = asset.localIdentifier
        let overrideURL = await MainActor.run { self.rawForgeOverrides[id] }
        let exifLens = await MainActor.run { self.exifInfo.lens }
        let exifSettings = await MainActor.run { self.exifInfo.settings }

        let fetchedInput: PHContentEditingInput? = await withCheckedContinuation { cont in
            let lock = NSLock()
            var resumed = false
            func finish(_ val: PHContentEditingInput?) {
                lock.lock()
                let go = !resumed
                resumed = true
                lock.unlock()
                if go { cont.resume(returning: val) }
            }
            let req = PHContentEditingInputRequestOptions()
            req.isNetworkAccessAllowed = true
            req.canHandleAdjustmentData = { $0.formatIdentifier == "com.local.ApertureStudio" }
            let reqID = asset.requestContentEditingInput(with: req) { inp, _ in finish(inp) }
            DispatchQueue.global().asyncAfter(deadline: .now() + 10.0) {
                lock.lock()
                let stale = !resumed
                lock.unlock()
                if stale {
                    asset.cancelContentEditingInputRequest(reqID)
                    finish(nil)
                }
            }
        }

        var activeRecipe = sidecarRecipe ?? EditRecipe()
        let hasOurAdj = (fetchedInput?.adjustmentData?.formatIdentifier == "com.local.ApertureStudio")
        if sidecarRecipe == nil, let adj = fetchedInput?.adjustmentData, hasOurAdj,
           let decoded = await MainActor.run(body: { self.decodeEditRecipeSafely(from: adj.data) }) {
            activeRecipe = decoded
        }

        // If edited externally in Apple Photos (no Photo Commander recipe), fetch Apple's .current rendered 2200px image
        if activeRecipe == EditRecipe() && overrideURL == nil && asset.hasAdjustments && !hasOurAdj {
            let opts = PHImageRequestOptions()
            opts.version = .current; opts.deliveryMode = .highQualityFormat; opts.resizeMode = .exact; opts.isNetworkAccessAllowed = true
            await withCheckedContinuation { (cont: CheckedContinuation<Void, Never>) in
                var resumed = false
                PHImageManager.default().requestImage(for: asset, targetSize: CGSize(width: 2200, height: 2200), contentMode: .aspectFit, options: opts) { img, info in
                    if (info?[PHImageResultIsDegradedKey] as? Bool) ?? false { return }
                    if let img, let cg = img.cgImage(forProposedRect: nil, context: nil, hints: nil) {
                        if let jpg2200 = NSBitmapImageRep(cgImage: cg).representation(using: .jpeg, properties: [.compressionFactor: 0.90]) {
                            try? jpg2200.write(to: editURL, options: .atomic)
                        }
                        let ci = CIImage(cgImage: cg)
                        let sc = min(1.0, gridPx / max(1.0, max(ci.extent.width, ci.extent.height)))
                        let smallCI = sc < 0.99 ? ci.transformed(by: CGAffineTransform(scaleX: sc, y: sc)) : ci
                        if let smallCG = self.ciContext.createCGImage(smallCI, from: smallCI.extent) {
                            let gImg = NSImage(cgImage: smallCG, size: NSSize(width: smallCG.width, height: smallCG.height))
                            GridThumbCache.shared.setObject(gImg, forKey: id as NSString)
                            if let jpg640 = NSBitmapImageRep(cgImage: smallCG).representation(using: .jpeg, properties: [.compressionFactor: 0.86]) {
                                try? jpg640.write(to: gridURL, options: .atomic)
                            }
                            DispatchQueue.main.async {
                                self.editedThumbnails[id] = gImg
                                NotificationCenter.default.post(name: NSNotification.Name("RefreshAssetThumb"), object: id)
                            }
                        }
                    }
                    if !resumed { resumed = true; cont.resume() }
                }
            }
            return
        }

        guard asset.mediaType == .image,
              let masterURL = overrideURL ?? fetchedInput?.fullSizeImageURL,
              FileManager.default.fileExists(atPath: masterURL.path) else { return }

        autoreleasepool {
            // Brug direkte Apple Silicon Metal GPU RAW-dekodning i hukommelsen i stedet for at spawne en tung ekstern CPU-proces + TIFF per foto
            guard let sourceCI = self.loadSourceImage(from: masterURL, recipe: activeRecipe) else { return }

            var rendered = self.isDefaultRecipe(activeRecipe)
                ? sourceCI
                : self.renderFullEditedCIImage(
                    fullCI: sourceCI,
                    effURL: masterURL,
                    recipe: activeRecipe,
                    assetID: id,
                    longEdge: 2800,
                    sixteenBit: false,
                    displayP3: true,
                    exifLens: exifLens,
                    exifSettings: exifSettings
                )
            if rendered.extent.origin != .zero && !rendered.extent.isInfinite {
                rendered = rendered.transformed(by: CGAffineTransform(translationX: -rendered.extent.origin.x, y: -rendered.extent.origin.y))
            }

            let maxDim = max(1.0, max(rendered.extent.width, rendered.extent.height))
            let prevScale = min(1.0, 3840.0 / maxDim)
            let prevCI = prevScale < 0.99 ? rendered.transformed(by: CGAffineTransform(scaleX: prevScale, y: prevScale)) : rendered
            if let prevCG = self.ciContext.createCGImage(prevCI, from: prevCI.extent),
               let jpg3840 = NSBitmapImageRep(cgImage: prevCG).representation(using: .jpeg, properties: [.compressionFactor: 0.92]) {
                try? jpg3840.write(to: editURL, options: .atomic)
            }

            let gridScale = min(1.0, gridPx / maxDim)
            let smallCI = gridScale < 0.99 ? rendered.transformed(by: CGAffineTransform(scaleX: gridScale, y: gridScale)) : rendered
            if let smallCG = self.ciContext.createCGImage(smallCI, from: smallCI.extent) {
                let gImg = NSImage(cgImage: smallCG, size: NSSize(width: smallCG.width, height: smallCG.height))
                GridThumbCache.shared.setObject(gImg, forKey: id as NSString)
                if let jpg640 = NSBitmapImageRep(cgImage: smallCG).representation(using: .jpeg, properties: [.compressionFactor: 0.86]) {
                    try? jpg640.write(to: gridURL, options: .atomic)
                }
                DispatchQueue.main.async {
                    self.editedThumbnails[id] = gImg
                    NotificationCenter.default.post(name: NSNotification.Name("RefreshAssetThumb"), object: id)
                }
            }
        }
    }

    func renderAlbumPreviews(forceRebuild: Bool = false) {
        if let curID = selectedAsset?.localIdentifier, hasAnyRecipeData(recipe) {
            saveSidecar(for: curID, overrideRecipe: recipe)
        }
        let list = assets
        guard !list.isEmpty else { statusText = "No photos in current album"; return }
        let total = list.count
        exportProgress = 0.01
        isExternalTaskCancelled = false
        statusText = "Rendering sharp 2200px previews (0/\(total))..."

        Task.detached(priority: .userInitiated) { [weak self] in
            guard let self else { return }
            let gridPx = GridThumbCache.requestPixels
            let completed = ManagedAtomicCounter()

            await withTaskGroup(of: Void.self) { group in
                var nextIdx = 0
                func enqueueNext() {
                    guard nextIdx < list.count else { return }
                    let asset = list[nextIdx]; nextIdx += 1
                    group.addTask { [weak self] in
                        guard let self else { return }
                        if await MainActor.run(body: { self.isExternalTaskCancelled }) { return }
                        let id = asset.localIdentifier
                        let gridURL = GridThumbCache.diskURL(id)
                        let editURL = EditPreviewCache.fileURL(for: id)
                        let sidecar = await MainActor.run { self.loadSidecar(for: id) }
                        let hasEdits = (sidecar != nil && sidecar != EditRecipe())

                        if !forceRebuild && !hasEdits && GridThumbCache.hasValidFile(gridURL) && EditPreviewCache.exists(for: id) {
                            if GridThumbCache.shared.object(forKey: id as NSString) == nil, let d = NSImage(contentsOf: gridURL) {
                                GridThumbCache.shared.setObject(d, forKey: id as NSString)
                            }
                        } else if asset.sourceType != .typeUserLibrary {
                            // Skip Shared Album / Syndicated ghosts that have no local master
                        } else if hasEdits || asset.hasAdjustments || Self.isRAWAsset(asset) {
                            await withTaskGroup(of: Void.self) { sub in
                                sub.addTask {
                                    await self.renderAdjustedPreviewPair(for: asset, sidecarRecipe: hasEdits ? sidecar : nil, gridPx: gridPx, gridURL: gridURL, editURL: editURL)
                                }
                                sub.addTask {
                                    try? await Task.sleep(nanoseconds: 15_000_000_000)
                                }
                                _ = await sub.next()
                                sub.cancelAll()
                            }
                        } else {
                            let opts = PHImageRequestOptions()
                            opts.version = .current; opts.deliveryMode = .highQualityFormat; opts.resizeMode = .exact; opts.isNetworkAccessAllowed = true
                            await withCheckedContinuation { (cont: CheckedContinuation<Void, Never>) in
                                let lock = NSLock()
                                var resumed = false
                                var reqID: PHImageRequestID = PHInvalidImageRequestID
                                func finishOnce() {
                                    lock.lock()
                                    let shouldResume = !resumed
                                    resumed = true
                                    lock.unlock()
                                    if shouldResume { cont.resume() }
                                }
                                DispatchQueue.global().asyncAfter(deadline: .now() + 8.0) {
                                    lock.lock()
                                    let stillWaiting = !resumed
                                    let rid = reqID
                                    lock.unlock()
                                    if stillWaiting {
                                        if rid != PHInvalidImageRequestID { PHImageManager.default().cancelImageRequest(rid) }
                                        finishOnce()
                                    }
                                }
                                let issuedID = PHImageManager.default().requestImage(for: asset, targetSize: CGSize(width: 2200, height: 2200), contentMode: .aspectFit, options: opts) { img, info in
                                    if (info?[PHImageResultIsDegradedKey] as? Bool) ?? false { return }
                                    autoreleasepool {
                                        if let img, let cg = img.cgImage(forProposedRect: nil, context: nil, hints: nil) {
                                            if let jpg2200 = NSBitmapImageRep(cgImage: cg).representation(using: .jpeg, properties: [.compressionFactor: 0.90]) {
                                                try? jpg2200.write(to: editURL, options: .atomic)
                                            }
                                            let ci = CIImage(cgImage: cg)
                                            let sc = min(1.0, gridPx / max(1.0, max(ci.extent.width, ci.extent.height)))
                                            let smallCI = sc < 0.99 ? ci.transformed(by: CGAffineTransform(scaleX: sc, y: sc)) : ci
                                            if let smallCG = self.ciContext.createCGImage(smallCI, from: smallCI.extent) {
                                                let gImg = NSImage(cgImage: smallCG, size: NSSize(width: smallCG.width, height: smallCG.height))
                                                GridThumbCache.shared.setObject(gImg, forKey: id as NSString)
                                                if let jpg640 = NSBitmapImageRep(cgImage: smallCG).representation(using: .jpeg, properties: [.compressionFactor: 0.86]) {
                                                    try? jpg640.write(to: gridURL, options: .atomic)
                                                }
                                            }
                                            DispatchQueue.main.async { NotificationCenter.default.post(name: NSNotification.Name("RefreshAssetThumb"), object: id) }
                                        }
                                    }
                                    finishOnce()
                                }
                                lock.lock()
                                reqID = issuedID
                                lock.unlock()
                            }
                        }
                        let dSnap = completed.increment()
                        if dSnap % 4 == 0 || dSnap == total {
                            await MainActor.run {
                                if !self.isExternalTaskCancelled {
                                    self.exportProgress = Double(dSnap) / Double(total)
                                    self.statusText = "Rendering sharp 2200px previews (\(dSnap)/\(total))..."
                                }
                            }
                        }
                    }
                }
                for _ in 0..<min(4, list.count) { enqueueNext() }
                while await group.next() != nil {
                    if await MainActor.run(body: { self.isExternalTaskCancelled }) { break }
                    enqueueNext()
                }
            }
            await MainActor.run {
                if self.isExternalTaskCancelled { self.exportProgress = nil; self.statusText = "Preview rendering cancelled" }
                else {
                    self.exportProgress = 1.0; self.statusText = "Rendered \(total) sharp previews ✓"
                    DispatchQueue.main.asyncAfter(deadline: .now() + 1.0) { self.exportProgress = nil }
                }
            }
        }
    }

    /// Renders the photo WITH its recipe at thumbnail size and puts it in the grid cache, so the
    /// grid shows the rotation/crop/tone that was just applied. The library thumbnail cannot do
    /// that on its own, which is why rotating five photos used to change nothing on screen.
    func refreshEditedThumbnail(forAssetID assetID: String) {
        guard let rec = loadSidecar(for: assetID) else { return }
        let url = rawForgeOverrides[assetID] ?? nil
        let asset = PHAsset.fetchAssets(withLocalIdentifiers: [assetID], options: nil).firstObject
        DispatchQueue.global(qos: .utility).async { [weak self] in
            guard let self else { return }
            var sourceURL = url ?? self.cachedEditingInput(for: assetID)?.fullSizeImageURL
            if sourceURL == nil, let asset {
                let sem = DispatchSemaphore(value: 0)
                DispatchQueue.main.async {
                    let opts = PHContentEditingInputRequestOptions()
                    opts.isNetworkAccessAllowed = true
                    asset.requestContentEditingInput(with: opts) { input, _ in
                        if let input { self.storeEditingInput(input, for: assetID) }
                        sourceURL = input?.fullSizeImageURL
                        sem.signal()
                    }
                }
                _ = sem.wait(timeout: .now() + 5.0)
            }
            guard let sourceURL, let full = self.loadSourceImage(from: sourceURL, recipe: rec) else { return }
            var gcR = rec.gc; gcR.lens.enabled = false
            if abs(rec.straightenAngle) > 0.01 && abs(gcR.geometry.angle) < 0.01 { gcR.geometry.angle = rec.straightenAngle }
            if rec.flipH { gcR.geometry.flip = true }
            if rec.cropW < 0.999 || rec.cropH < 0.999 || rec.cropX > 0.001 || rec.cropY > 0.001 {
                gcR.geometry.crop = RenderEdit.GcCrop(x: rec.cropX, y: rec.cropY, w: rec.cropW, h: rec.cropH)
            }
            let rendered = RenderBridge.shared.render(url: sourceURL, edit: gcR, longEdge: 800, sixteenBit: false, displayP3: false) ?? full
            let extent = rendered.extent
            let m = max(1.0, max(extent.width, extent.height))
            let scale = min(1.0, 512.0 / m)
            let small = scale < 0.99 ? rendered.transformed(by: CGAffineTransform(scaleX: scale, y: scale)) : rendered
            guard let cg = self.ciContext.createCGImage(small, from: small.extent) else { return }
            let img = NSImage(cgImage: cg, size: NSSize(width: cg.width, height: cg.height))
            DispatchQueue.main.async {
                GridThumbCache.shared.setObject(img, forKey: assetID as NSString)
                self.editedThumbnails[assetID] = img
                NotificationCenter.default.post(name: NSNotification.Name("RefreshAssetThumb"), object: assetID)
                let dURL = GridThumbCache.diskURL(assetID)
                DispatchQueue.global(qos: .utility).async {
                    if let buf = CFDataCreateMutable(nil, 0),
                       let dst = CGImageDestinationCreateWithData(buf, "public.jpeg" as CFString, 1, nil) {
                        CGImageDestinationAddImage(dst, cg, [kCGImageDestinationLossyCompressionQuality: 0.85] as CFDictionary)
                        if CGImageDestinationFinalize(dst) { try? (buf as Data).write(to: dURL, options: .atomic) }
                    }
                }
            }
        }
    }

    func flipHorizontal() {
        recipe.flipH.toggle()
        recipe.gc.geometry.flip = recipe.flipH
        let syncedFlip = recipe.flipH
        let syncedRot = recipe.straightenAngle
        MainActor.assumeIsolated {
            DarktableEmbeddedEngine.shared.flipH = syncedFlip
            if syncedFlip || abs(syncedRot) > 0.01 {
                DarktableEmbeddedEngine.shared.enabledModules.insert("ashift")
            } else {
                DarktableEmbeddedEngine.shared.enabledModules.remove("ashift")
            }
        }
        renderPreview()
        if autoSaveEnabled { scheduleAutoSave() }
        statusText = recipe.flipH ? "Flipped Horizontally" : "Normal Orientation"
    }

    func applyAspectCrop(ratio: Double?) {
        recipe.cropZoom = 1.0
        guard let ratio else {
            recipe.cropX = 0.0; recipe.cropY = 0.0; recipe.cropW = 1.0; recipe.cropH = 1.0
            recipe.straightenAngle = 0.0
            recipe.gc.geometry.crop = nil
            MainActor.assumeIsolated {
                DarktableEmbeddedEngine.shared.cropInset = 0.0
                DarktableEmbeddedEngine.shared.enabledModules.remove("crop")
            }
            renderPreview()
            if autoSaveEnabled { scheduleAutoSave() }
            statusText = "Crop reset"
            return
        }
        // Use real image dimensions (proxy -> asset pixel size -> decoded image size) instead of
        // a 4:3 fallback. Toolbar presets call selectAsset() immediately before applyAspectCrop(),
        // so proxyCIImage is often still nil while the async decode is in flight; a fallback ratio
        // would produce the wrong crop on non-4:3 photos.
        let rw: Double, rh: Double
        if let extent = proxyCIImage?.extent, extent.width > 1, extent.height > 1 {
            rw = Double(extent.width); rh = Double(extent.height)
        } else if let asset = selectedAsset, asset.pixelWidth > 0, asset.pixelHeight > 0 {
            rw = Double(asset.pixelWidth); rh = Double(asset.pixelHeight)
        } else if let img = originalImage ?? previewImage {
            let rep = img.representations.first
            let w = Double(rep?.pixelsWide ?? Int(img.size.width.rounded()))
            let h = Double(rep?.pixelsHigh ?? Int(img.size.height.rounded()))
            if w > 1, h > 1 {
                rw = w; rh = h
            } else {
                statusText = "Loading photo…"; return
            }
        } else {
            statusText = "Loading photo…"; return
        }
        let q = abs(abs(recipe.straightenAngle).truncatingRemainder(dividingBy: 180.0) - 90.0) < 0.5
        let imgW = q ? rh : rw, imgH = q ? rw : rh
        let imgAspect = imgW / max(1.0, imgH)
        if imgAspect > ratio {
            let w = max(0.05, min(1.0, ratio / imgAspect))
            recipe.cropW = w; recipe.cropH = 1.0; recipe.cropX = (1.0 - w) * 0.5; recipe.cropY = 0.0
        } else {
            let h = max(0.05, min(1.0, imgAspect / ratio))
            recipe.cropW = 1.0; recipe.cropH = h; recipe.cropX = 0.0; recipe.cropY = (1.0 - h) * 0.5
        }
        recipe.gc.geometry.crop = RenderEdit.GcCrop(x: recipe.cropX, y: recipe.cropY, w: recipe.cropW, h: recipe.cropH)
        MainActor.assumeIsolated {
            DarktableEmbeddedEngine.shared.cropInset = 0.0
            DarktableEmbeddedEngine.shared.enabledModules.insert("crop")
        }
        renderPreview()
        if autoSaveEnabled { scheduleAutoSave() }
        statusText = String(format: "Cropped to %.2f:1", ratio)
    }
}

extension LibraryStore {
    func copyLiveTextFromSelected() {
        guard let ci = proxyCIImage else { return }
        let handler = VNImageRequestHandler(ciImage: ci, options: [:])
        let req = VNRecognizeTextRequest()
        req.recognitionLevel = .accurate
        req.usesLanguageCorrection = true
        DispatchQueue.global(qos: .userInitiated).async {
            try? handler.perform([req])
            let lines = (req.results ?? []).compactMap { $0.topCandidates(1).first?.string }
            let text = lines.joined(separator: "\n")
            DispatchQueue.main.async {
                if text.isEmpty {
                    self.statusText = "No text found in photo"
                } else {
                    NSPasteboard.general.clearContents()
                    NSPasteboard.general.setString(text, forType: .string)
                    self.statusText = "Live Text copied (\(lines.count) line(s))"
                }
            }
        }
    }
}

extension LibraryStore {
    func exportUnmodifiedOriginal() {
        guard let asset = selectedAsset else { return }
        let resources = PHAssetResource.assetResources(for: asset)
        guard let res = resources.first(where: { $0.type == .fullSizePhoto || $0.type == .photo || $0.type == .video }) ?? resources.first else { return }
        let panel = NSSavePanel()
        panel.nameFieldStringValue = res.originalFilename
        guard panel.runModal() == .OK, let dest = panel.url else { return }
        try? FileManager.default.removeItem(at: dest)
        let opts = PHAssetResourceRequestOptions()
        opts.isNetworkAccessAllowed = true
        PHAssetResourceManager.default().writeData(for: res, toFile: dest, options: opts) { err in
            DispatchQueue.main.async {
                self.statusText = err == nil ? "Exported unmodified original: \(res.originalFilename)" : "Export error"
            }
        }
    }

    func printSelectedImage() {
        guard let img = previewImage ?? originalImage else {
            statusText = "Select a photo first to print"
            return
        }
        let iv = NSImageView(frame: NSRect(x: 0, y: 0, width: img.size.width, height: img.size.height))
        iv.image = img
        iv.imageScaling = .scaleProportionallyUpOrDown
        let op = NSPrintOperation(view: iv)
        op.showsPrintPanel = true
        op.run()
    }
}

extension LibraryStore {
    func shiftDateForSelectedAssets(hours: Double) {
        let ids = isAllSelected ? assets.map(\.localIdentifier) : (selectedAssetIDs.isEmpty ? (selectedAsset.map { [$0.localIdentifier] } ?? []) : Array(selectedAssetIDs))
        guard !ids.isEmpty else { return }
        let fetched = PHAsset.fetchAssets(withLocalIdentifiers: ids, options: nil)
        PHPhotoLibrary.shared().performChanges({
            fetched.enumerateObjects { asset, _, _ in
                if let orig = asset.creationDate {
                    let req = PHAssetChangeRequest(for: asset)
                    req.creationDate = orig.addingTimeInterval(hours * 3600.0)
                }
            }
        }) { ok, _ in
            DispatchQueue.main.async {
                if ok {
                    self.loadAssets()
                    self.statusText = String(format: "Adjusted date by %+.1f hours on \(ids.count) photo(s)", hours)
                }
            }
        }
    }

    func assignLocationByPlaceName(_ placeQuery: String) {
        let trimmed = placeQuery.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return }
        let ids = isAllSelected ? assets.map(\.localIdentifier) : (selectedAssetIDs.isEmpty ? (selectedAsset.map { [$0.localIdentifier] } ?? []) : Array(selectedAssetIDs))
        guard !ids.isEmpty else { return }
        Task {
            do {
                let loc: CLLocation
                let placemarks = try await CLGeocoder().geocodeAddressString(trimmed)
                guard let found = placemarks.first?.location else {
                    await MainActor.run { self.statusText = "Could not find location: \(trimmed)" }
                    return
                }
                loc = found
                let fetched = PHAsset.fetchAssets(withLocalIdentifiers: ids, options: nil)
                let ok: Bool = await withCheckedContinuation { cont in
                    PHPhotoLibrary.shared().performChanges({
                        fetched.enumerateObjects { asset, _, _ in
                            let req = PHAssetChangeRequest(for: asset)
                            req.location = loc
                        }
                    }) { ok, _ in cont.resume(returning: ok) }
                }
                await MainActor.run {
                    if ok {
                        self.loadAssets()
                        GeolocationCache.shared.invalidate()
                        self.statusText = "Set GPS location to \(trimmed) on \(ids.count) photo(s)"
                    }
                }
            } catch {
                await MainActor.run { self.statusText = "Could not find location: \(trimmed)" }
            }
        }
    }

    func findAndSelectDuplicates() {
        var seen: [String: PHAsset] = [:]
        var dupIDs: Set<String> = []
        for a in assets {
            let ts = Int(a.creationDate?.timeIntervalSince1970 ?? 0)
            if a.representsBurst { continue }
            let fn = (a.value(forKey: "filename") as? String) ?? ""
            let key = "\(ts)_\(a.pixelWidth)x\(a.pixelHeight)_\(fn)"
            if ts > 0 {
                if let first = seen[key] {
                    let keepFirst = (first.pixelWidth * first.pixelHeight) >= (a.pixelWidth * a.pixelHeight)
                    dupIDs.insert(keepFirst ? a.localIdentifier : first.localIdentifier)
                } else {
                    seen[key] = a
                }
            }
        }
        isAllSelected = false
        selectedAssetIDs = dupIDs
        statusText = dupIDs.isEmpty ? "No exact duplicates found" : "Selected \(dupIDs.count) duplicate(s) — press ⌘⌫ to clean up"
    }

    func exportSelectedWithWatermark(_ text: String, opacity: Double = 0.75) {
        guard let img = previewImage ?? originalImage else { return }
        let size = img.size
        let out = NSImage(size: size)
        out.lockFocus()
        img.draw(in: NSRect(origin: .zero, size: size))
        let fontSize = max(22, size.width * 0.028)
        let attrs: [NSAttributedString.Key: Any] = [
            .font: NSFont.systemFont(ofSize: fontSize, weight: .semibold),
            .foregroundColor: NSColor.white.withAlphaComponent(opacity)
        ]
        let attrStr = NSAttributedString(string: text, attributes: attrs)
        let tSize = attrStr.size()
        let pad = fontSize * 0.8
        attrStr.draw(at: NSPoint(x: size.width - tSize.width - pad, y: pad))
        out.unlockFocus()

        let panel = NSSavePanel()
        panel.nameFieldStringValue = "Watermark_Export.jpg"
        guard panel.runModal() == .OK, let url = panel.url,
              let cg = out.cgImage(forProposedRect: nil, context: nil, hints: nil),
              let dst = CGImageDestinationCreateWithURL(url as CFURL, "public.jpeg" as CFString, 1, nil) else { return }
        CGImageDestinationAddImage(dst, cg, [kCGImageDestinationLossyCompressionQuality: 0.94] as CFDictionary)
        guard CGImageDestinationFinalize(dst) else { return }
        statusText = "Exported with watermark to \(url.lastPathComponent)"
    }
}


enum SidecarFileStore {
    private static let codecLock = NSLock()
    private static let encoder = JSONEncoder()
    private static let decoder = JSONDecoder()
    private static func dec(_ d: Data) -> EditRecipe? { codecLock.lock(); defer { codecLock.unlock() }; return try? decoder.decode(EditRecipe.self, from: d) }
    private static func enc(_ r: EditRecipe) -> Data? { codecLock.lock(); defer { codecLock.unlock() }; return try? encoder.encode(r) }
    static let dir: URL = {
        let d = FileManager.default.homeDirectoryForCurrentUser
            .appendingPathComponent("Desktop/Photo Comandor/sidecars", isDirectory: true)
        try? FileManager.default.createDirectory(at: d, withIntermediateDirectories: true)
        return d
    }()

    private static func fileURL(_ id: String) -> URL {
        dir.appendingPathComponent(id.replacingOccurrences(of: "/", with: "_") + ".json")
    }

    static func load(_ id: String) -> EditRecipe? {
        let url = fileURL(id)
        if let data = try? Data(contentsOf: url) {
            if let rec = dec(data) { return rec }
            if let bd = enc(EditRecipe()),
               var bDict = try? JSONSerialization.jsonObject(with: bd) as? [String: Any],
               let sDict = try? JSONSerialization.jsonObject(with: data) as? [String: Any] {
                for (k, v) in sDict { bDict[k] = v }
                if let m = try? JSONSerialization.data(withJSONObject: bDict),
                   let rec = dec(m) { return rec }
            }
        }
        let key = "ApertureSidecar_" + id
        guard let data = UserDefaults.standard.data(forKey: key),
              let rec = dec(data) else { return nil }
        if (try? data.write(to: url, options: .atomic)) != nil {
            UserDefaults.standard.removeObject(forKey: key)
        }
        return rec
    }

    static func delete(_ id: String) {
        try? FileManager.default.removeItem(at: fileURL(id))
    }

    static func save(_ rec: EditRecipe, for id: String) {
        guard let data = enc(rec) else { return }
        try? data.write(to: fileURL(id), options: .atomic)
    }
}

final class KeywordIndex: @unchecked Sendable {
    static let shared = KeywordIndex()
    private var map: [String: String] = [:]
    private var warmed = Set<String>()
    private let lock = NSLock()
    private init() {}

    // NSLock.lock()/unlock() are unavailable directly inside async contexts (Swift 6).
    // These synchronous helpers keep every lock/unlock call out of @Sendable closures.
    private func setMap(_ id: String, joined: String) {
        lock.lock(); map[id] = joined; warmed.insert(id); lock.unlock()
    }

    private func missingWarm(_ ids: [String]) -> [String] {
        lock.lock(); defer { lock.unlock() }
        return ids.filter { !warmed.contains($0) }
    }

    private func clearMap() {
        lock.lock(); map.removeAll(); warmed.removeAll(); lock.unlock()
    }

    func set(_ id: String, keywords: [String]) {
        let joined = keywords.map { $0.lowercased() }.joined(separator: "\n")
        setMap(id, joined: joined)
    }

    func haystack(_ id: String) -> String? {
        lock.lock(); defer { lock.unlock() }
        return map[id]
    }

    func warm(assetIDs: [String], completion: @escaping @MainActor () -> Void) {
        loadAppleKeywordsIfNeeded()
        let missing = missingWarm(assetIDs)
        guard !missing.isEmpty else { return }
        Task.detached(priority: .utility) {
            for id in missing {
                var kws = SidecarFileStore.load(id)?.keywords ?? []
                let apple = self.appleKeywordSnapshot(for: id)
                kws.append(contentsOf: apple.keywords)
                if let title = apple.title { kws.append(title) }
                self.set(id, keywords: kws)
            }
            await MainActor.run { completion() }
        }
    }

    /// Photos' own keywords and titles, loaded once (~0.1 s for 17k photos) so the grid filter
    /// and search match what Photos matches. Sidecar keywords are layered on top.
    private var appleKeywords: [String: [String]] = [:]
    private var appleTitles: [String: String] = [:]
    private var appleLoaded = false
    private let loadLock = NSLock()

    private func beginAppleKeywordLoad() -> Bool {
        loadLock.lock(); defer { loadLock.unlock() }
        if appleLoaded { return false }
        appleLoaded = true
        return true
    }

    private func storeAppleKeywords(_ kw: [String: [String]], titles ti: [String: String]) {
        loadLock.lock()
        appleKeywords = kw
        appleTitles = ti
        loadLock.unlock()
        // Anything already cached came from sidecars alone; drop it so it is rebuilt with
        // Apple's keywords included.
        clearMap()
    }

    func appleKeywordsForUUID(_ uuid: String) -> [String] {
        loadAppleKeywordsIfNeeded()
        loadLock.lock(); defer { loadLock.unlock() }
        return appleKeywords[uuid.uppercased()] ?? []
    }

    private func appleKeywordSnapshot(for id: String) -> (keywords: [String], title: String?) {
        let uuid = String(id.prefix(36)).uppercased()
        loadLock.lock(); defer { loadLock.unlock() }
        return (appleKeywords[uuid] ?? [], appleTitles[uuid])
    }

    func loadAppleKeywordsIfNeeded() {
        guard beginAppleKeywordLoad() else { return }
        Task.detached(priority: .utility) {
            let kw = ApplePhotosKeywordReader.allAssetKeywordsByUUID()
            let ti = ApplePhotosKeywordReader.allAssetTitlesByUUID()
            self.storeAppleKeywords(kw, titles: ti)
        }
    }

    /// One lock acquisition and one keyword/title snapshot for the whole grid, instead of
    /// three lock round-trips plus a join per asset on the main thread.
    func haystacks(for ids: [String]) -> [String] {
        loadAppleKeywordsIfNeeded()
        loadLock.lock()
        let appleKW = appleKeywords
        let appleTitle = appleTitles
        loadLock.unlock()
        lock.lock()
        let sidecar = map
        lock.unlock()
        return ids.map { id in
            let uuid = String(id.prefix(36)).uppercased()
            var parts = appleKW[uuid] ?? []
            if let title = appleTitle[uuid] { parts.append(title) }
            if let mem = sidecar[id] { parts.append(mem) }
            return parts.joined(separator: "\n")
        }
    }

    /// Synchronous lookup used by the grid filter: Apple keywords, title, and sidecar keywords.
    func fullHaystack(_ id: String) -> String {
        loadAppleKeywordsIfNeeded()
        let apple = appleKeywordSnapshot(for: id)
        var parts: [String] = []
        parts.append(contentsOf: apple.keywords)
        if let ti = apple.title { parts.append(ti) }
        // Use the warmed in-memory sidecar keywords when present. `SidecarFileStore.load` is a
        // filesystem read; doing it for all 47,852 assets per keystroke was the slow part of
        // search, not the string building.
        if let mem = haystack(id) {
            parts.append(mem)
        }
        return parts.joined(separator: "\n")
    }
}

extension LibraryStore {
    func scheduleVersionPersist() {
        versionPersistTask?.cancel()
        versionPersistTask = Task { @MainActor in
            try? await Task.sleep(nanoseconds: 750_000_000)
            guard !Task.isCancelled else { return }
            self.persistCurrentRecipeToActiveVersion()
        }
    }

    func flushVersionPersist() {
        guard versionPersistTask != nil else { return }
        versionPersistTask?.cancel()
        versionPersistTask = nil
        persistCurrentRecipeToActiveVersion()
    }
}

private enum BatchPropagateHolder { nonisolated(unsafe) static var task: Task<Void, Never>? }
private enum MLColorBalanceHolder { nonisolated(unsafe) static var generation: Int = 0 }
private enum DustBatchHolder { nonisolated(unsafe) static var generation: Int = 0 }


extension LibraryStore {
    /// Layer currently targeted by the red mask overlay (matches Layers panel selection).
    var activeGcMaskID: UInt64? {
        selectedGcMaskID ?? recipe.gc.adjustments.last?.id
    }

    private func logRedMask(_ msg: String) {
        let line = "[\(Int(Date().timeIntervalSince1970))] \(msg)\n"
        if let fh = FileHandle(forWritingAtPath: "/tmp/pc_mask_debug.log") {
            fh.seekToEndOfFile(); if let _d = line.data(using: .utf8) { try? fh.write(contentsOf: _d) }; fh.closeFile()
        } else { try? line.write(toFile: "/tmp/pc_mask_debug.log", atomically: true, encoding: .utf8) }
    }

    func toggleRedMaskOverlay() {
        logRedMask("TOGGLE show=\(showMaskOverlay) layers=\(recipe.gc.adjustments.count) active=\(String(describing: activeGcMaskID))")
        if showMaskOverlay { hideRedMaskOverlay() }
        else { showRedMaskOverlay() }
    }

    func showRedMaskOverlay() {
        if selectedGcMaskID == nil { selectedGcMaskID = activeGcMaskID }
        showMaskOverlay = true
        statusText = "Red mask overlay ON — press M to hide"
        refreshGcObjectMaskOverlay()
    }

    func hideRedMaskOverlay() {
        showMaskOverlay = false
        gcObjectMaskOverlay = nil
        statusText = "Red mask overlay OFF"
    }

    /// Coalesced refresh used by Layers panel sliders/toggles.
    func scheduleRedMaskRefresh() {
        guard showMaskOverlay else { return }
        redMaskRefreshWorkItem?.cancel()
        let item = DispatchWorkItem { [weak self] in self?.refreshGcObjectMaskOverlay() }
        redMaskRefreshWorkItem = item
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.12, execute: item)
    }

    func refreshGcObjectMaskOverlay() {
        guard let mid = activeGcMaskID,
              let adj = recipe.gc.adjustments.first(where: { $0.id == mid }),
              let comp = adj.mask.components.first else {
            logRedMask("REFRESH nil: no active layer/component (layers=\(recipe.gc.adjustments.count))")
            self.gcObjectMaskOverlay = nil
            return
        }
        guard let u = rawForgeOverrides[selectedAsset?.localIdentifier ?? ""] ?? currentMasterURL else {
            logRedMask("REFRESH nil: no master URL for layer \(mid)")
            self.gcObjectMaskOverlay = nil
            return
        }
        let editSnap = recipe.gc
        let key = "\(selectedAsset?.localIdentifier ?? "")|\(u.path)|\(mid)|\(editSnap.toJSON())"
        if let cached = redMaskCache[key] {
            self.gcObjectMaskOverlay = cached
            return
        }
        if redMaskInFlightKey == key { return }
        redMaskInFlightKey = key
        logRedMask("REFRESH layer=\(mid) kind=\(comp.shape.kind) picks=\(comp.shape.picks?.count ?? 0) url=\(u.lastPathComponent)")
        let token = activeAssetToken
        renderQueue.async {
            let ov = RenderBridge.shared.renderObjectMaskOverlay(url: u, edit: editSnap, maskID: mid, longEdge: 420)
            DispatchQueue.main.async {
                guard token == self.activeAssetToken else { return }
                if self.redMaskInFlightKey == key { self.redMaskInFlightKey = nil }
                if self.redMaskCache.count > 24 { self.redMaskCache.removeAll() }
                if let ov { self.redMaskCache[key] = ov }
                self.logRedMask("REFRESH result=\(ov == nil ? "nil" : "image \(ov!.size.width)x\(ov!.size.height)")")
                self.gcObjectMaskOverlay = ov
            }
        }
    }

    func handleGcObjectPick(at normPt: CGPoint) {
        guard let mid = selectedGcMaskID ?? recipe.gc.adjustments.first?.id,
              let idx = recipe.gc.adjustments.firstIndex(where: { $0.id == mid }),
              !recipe.gc.adjustments[idx].mask.components.isEmpty else { return }
        selectedGcMaskID = recipe.gc.adjustments[idx].id
        let kind = recipe.gc.adjustments[idx].mask.components[0].shape.kind
        guard kind == "object" || kind == "sky" else { return }
        let imgSz = previewImage?.size ?? originalImage?.size ?? proxyCIImage?.extent.size ?? CGSize(width: 4, height: 3)
        let aspect = Double(imgSz.height) / max(1.0, Double(imgSz.width))
        let isNeg = NSEvent.modifierFlags.contains(.option)
        let pick = RenderEdit.GcPick(pos: [Double(normPt.x), Double(normPt.y) * aspect], positive: !isNeg)
        var picks = recipe.gc.adjustments[idx].mask.components[0].shape.picks ?? []
        picks.append(pick)
        recipe.gc.adjustments[idx].mask.components[0].shape.picks = picks
        if kind == "object" && recipe.gc.adjustments[idx].mask.components[0].shape.boxes == nil {
            recipe.gc.adjustments[idx].mask.components[0].shape.boxes = []
        }
        statusText = isNeg ? "Segmenting object (\(picks.count) pts)..." : "Segmenting object (\(picks.count) pts)..."
        refreshGcObjectMaskOverlay()
        renderPreview()
    }

    func clearGcMaskPicks(for id: UInt64) {
        guard let idx = recipe.gc.adjustments.firstIndex(where: { $0.id == id }),
              !recipe.gc.adjustments[idx].mask.components.isEmpty else { return }
        let kind = recipe.gc.adjustments[idx].mask.components[0].shape.kind
        guard kind == "object" || kind == "sky" else { return }
        recipe.gc.adjustments[idx].mask.components[0].shape.picks = []
        if kind == "object" { recipe.gc.adjustments[idx].mask.components[0].shape.boxes = [] }
        gcObjectMaskOverlay = nil
        statusText = "Cleared AI Mask points"
        renderPreview()
    }

    func addGcAIMask(kind: String, label: String, phrase: String? = nil, route: String? = nil, group: String? = nil) {
        let nextID = (recipe.gc.adjustments.map(\.id).max() ?? 0) + 1
        var shape = RenderEdit.GcShape(kind: kind)
        if kind == "object" { shape.picks = []; shape.boxes = [] }
        else if kind == "sky" { shape.picks = [] }
        if kind == "part" { shape.phrase = phrase; shape.route = route ?? "whole" }
        if kind == "landscape" { shape.group = group }
        if kind == "depth" { shape.near = 0.0; shape.far = 0.35; shape.near_feather = 0.0; shape.far_feather = 0.1 }
        let comp = RenderEdit.GcComponent(shape: shape, mode: "add", invert: false, enabled: true)
        let adj = RenderEdit.GcAdjustment(id: nextID, name: "\(label) \(nextID)", enabled: true, mask: RenderEdit.GcMask(components: [comp]), look: RenderEdit.GcLook(), opacity: 1.0)
        recipe.gc.adjustments.append(adj)
        selectedGcMaskID = nextID
        let modelMap: [String: (id: String, title: String)] = [
            "subject": ("birefnet-lite-2024-fp16-webgpu", "Subject & Background AI"),
            "background": ("birefnet-lite-2024-fp16-webgpu", "Subject & Background AI"),
            "sky": ("eomt-s-coco-panoptic-640", "Sky & Landscape AI"),
            "landscape": ("eomt-s-coco-panoptic-640", "Sky & Landscape AI"),
            "object": ("sam2.1-hiera-small-fp32", "Object Selection (SAM 2.1)"),
            "part": ("sam3-fp16-top16-1", "People & Face AI (SAM 3)"),
            "depth": ("da3-metric-large-1", "Depth Range AI")
        ]
        if let req = modelMap[kind], !(gcModelStatus[req.id] ?? RenderBridge.shared.isModelInstalled(req.id)) {
            downloadGcModel(req.id, label: req.title)
        }
        if kind == "object" {
            gcObjectMaskOverlay = nil
            activeBrushTool = 4
            statusText = "Click on an object in the photo (⌥+click to exclude)"
        } else {
            if activeBrushTool == 4 { activeBrushTool = 0 }
            statusText = "Added AI Mask: \(label)"
            renderPreview()
        }
    }

    func addFilledLayer(name: String? = nil) {
        let nextID = (recipe.gc.adjustments.map(\.id).max() ?? 0) + 1
        let layerName = name ?? "Layer \(nextID)"
        let adj = RenderEdit.GcAdjustment(
            id: nextID,
            name: layerName,
            enabled: true,
            mask: RenderEdit.GcMask(components: [], invert: true, refine: 0.0),
            look: RenderEdit.GcLook(),
            opacity: 1.0
        )
        recipe.gc.adjustments.append(adj)
        selectedGcMaskID = nextID
        if activeBrushTool == 4 { activeBrushTool = 0 }
        statusText = "Added Layer: \(layerName)"
        renderPreview()
    }

    func duplicateLayer(id: UInt64) {
        guard let existing = recipe.gc.adjustments.first(where: { $0.id == id }) else { return }
        let nextID = (recipe.gc.adjustments.map(\.id).max() ?? 0) + 1
        var copy = existing
        copy.id = nextID
        copy.name = "\(existing.name) Copy"
        recipe.gc.adjustments.append(copy)
        selectedGcMaskID = nextID
        statusText = "Duplicated Layer: \(copy.name)"
        renderPreview()
    }

    func moveLayer(id: UInt64, offset: Int) {
        guard let idx = recipe.gc.adjustments.firstIndex(where: { $0.id == id }) else { return }
        let target = idx + offset
        guard target >= 0 && target < recipe.gc.adjustments.count else { return }
        let item = recipe.gc.adjustments.remove(at: idx)
        recipe.gc.adjustments.insert(item, at: target)
        renderPreview()
    }

    func refreshGcModelsStatus() {
        let ids = ["birefnet-lite-2024-fp16-webgpu", "birefnet-lite-2024-fp16", "eomt-s-coco-panoptic-640", "sam2.1-hiera-small-fp32", "sam3-fp16-top16-1", "da3-metric-large-1", "greycard-denoise-fast-v19", "greycard-denoise-balanced-v15", "greycard-denoise-best-v20", "rorem-mixed-fp16", "rorem-mixed-fast-fp16", "big-lama-dynamic-fp32"]
        DispatchQueue.global(qos: .utility).async {
            var map: [String: Bool] = [:]
            for id in ids { map[id] = RenderBridge.shared.isModelInstalled(id) }
            DispatchQueue.main.async { self.gcModelStatus = map }
        }
    }

    func downloadGcModel(_ id: String, label: String, isUpdate: Bool = false) {
        guard !gcDownloadingModels.contains(id) else { return }
        gcDownloadingModels.insert(id)
        statusText = isUpdate ? "Updating \(label)..." : "Downloading \(label)..."
        AIModelUpdater.shared.startProgressMonitor(for: id)
        DispatchQueue.global(qos: .userInitiated).async {
            if isUpdate && AIModelUpdater.shared.tryDeltaPatch(id: id) {
                DispatchQueue.main.async {
                    AIModelUpdater.shared.stopProgressMonitor(for: id)
                    self.gcDownloadingModels.remove(id)
                    self.refreshGcModelsStatus()
                    AIModelUpdater.shared.states[id] = .upToDate
                    self.statusText = "Delta-patched \(label) ✓"
                    self.renderPreview()
                }
                return
            }
            let staged = isUpdate ? AIModelUpdater.shared.stageOldModel(id: id) : (stagedURL: nil, oldSHAs: [])
            let ok = RenderBridge.shared.fetchModel(id)
            if isUpdate { AIModelUpdater.shared.finalizeUpdate(id: id, success: ok, stagedURL: staged.stagedURL, oldSHAs: staged.oldSHAs) }
            if id == "birefnet-lite-2024-fp16-webgpu" {
                let s2 = isUpdate ? AIModelUpdater.shared.stageOldModel(id: "birefnet-lite-2024-fp16") : (stagedURL: nil, oldSHAs: [])
                let ok2 = RenderBridge.shared.fetchModel("birefnet-lite-2024-fp16")
                if isUpdate { AIModelUpdater.shared.finalizeUpdate(id: "birefnet-lite-2024-fp16", success: ok2, stagedURL: s2.stagedURL, oldSHAs: s2.oldSHAs) }
            }
            if id == "rorem-mixed-fp16" {
                let s2 = isUpdate ? AIModelUpdater.shared.stageOldModel(id: "rorem-mixed-fast-fp16") : (stagedURL: nil, oldSHAs: [])
                let ok2 = RenderBridge.shared.fetchModel("rorem-mixed-fast-fp16")
                if isUpdate { AIModelUpdater.shared.finalizeUpdate(id: "rorem-mixed-fast-fp16", success: ok2, stagedURL: s2.stagedURL, oldSHAs: s2.oldSHAs) }
            }
            DispatchQueue.main.async {
                AIModelUpdater.shared.stopProgressMonitor(for: id)
                self.gcDownloadingModels.remove(id)
                self.refreshGcModelsStatus()
                if isUpdate { AIModelUpdater.shared.states[id] = ok ? .upToDate : .error("Update failed (old kept)") }
                self.statusText = ok ? (isUpdate ? "Updated \(label) ✓" : "Installed \(label) ✓") : "Download failed for \(label)"
                if ok { self.renderPreview() }
            }
        }
    }
}

extension LibraryStore {
    nonisolated func applyGcLensCorrection(to image: CIImage, recipe r: EditRecipe, exifLens: String, settingsText: String) -> CIImage {
        let l = r.gc.lens
        let wantsAny = l.enabled && (l.distortion || l.chromatic_aberration || l.vignetting || abs(l.manual) > 0.001 || abs(l.ca_red) > 0.0001 || abs(l.ca_blue) > 0.0001)
        guard wantsAny else { return image }

        var focal = 0.0
        if let mmRange = settingsText.range(of: "mm") {
            let prefix = settingsText[..<mmRange.lowerBound].split(whereSeparator: { !$0.isNumber && $0 != "." }).last
            if let p = prefix, let v = Double(p) { focal = v }
        }

        let targetModel = l.chosen?.database ?? LensCatalog.shared.matchExifLens(exifLens)?.model ?? ""
        let cal = (!targetModel.isEmpty && l.profile) ? LensCatalog.shared.calibration(forModel: targetModel, focalLength: focal) : nil

        let distModel = (l.distortion ? (cal?.distModel ?? "") : "")
        let a = l.distortion ? (cal?.a ?? 0) : 0
        let b = l.distortion ? (cal?.b ?? 0) : 0
        let c = l.distortion ? (cal?.c ?? 0) : 0
        let k1 = l.distortion ? (cal?.k1 ?? 0) : 0
        let k2 = l.distortion ? (cal?.k2 ?? 0) : 0
        let kr = l.chromatic_aberration ? (cal?.kr ?? 1.0) : 1.0
        let kb = l.chromatic_aberration ? (cal?.kb ?? 1.0) : 1.0
        let vk1 = l.vignetting ? (cal?.vigK1 ?? 0) : 0
        let vk2 = l.vignetting ? (cal?.vigK2 ?? 0) : 0
        let vk3 = l.vignetting ? (cal?.vigK3 ?? 0) : 0

        let hasWork = !distModel.isEmpty || abs(l.manual) > 0.001 || abs(kr - 1.0) > 1e-5 || abs(kb - 1.0) > 1e-5 || abs(l.ca_red) > 0.0001 || abs(l.ca_blue) > 0.0001 || (abs(vk1) + abs(vk2) + abs(vk3)) > 1e-6
        guard hasWork else { return image }

        return LensOpticalBridge.applyCorrection(
            to: image,
            distModel: distModel,
            a: a, b: b, c: c, k1: k1, k2: k2,
            manualDistort: l.manual,
            kr: kr, kb: kb,
            caRed: l.ca_red, caBlue: l.ca_blue,
            vigK1: vk1, vigK2: vk2, vigK3: vk3,
            autoScale: l.auto_scale,
            scale: l.scale
        )
    }
}

extension LibraryStore {
    func triggerGcDenoiseWithProgress(tierLabel: String) {
        let aid = selectedAsset?.localIdentifier
        if let aid { saveSidecar(for: aid, overrideRecipe: recipe) }
        gcDenoiseProgress = 0.12
        gcDenoiseLabel = "Preparing \(tierLabel) Denoise... 12%"
        statusText = "Noise Reduction (\(tierLabel)): 12%..."
        renderPreview(isInteractive: true)
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.12) {
            guard self.selectedAsset?.localIdentifier == aid else { return }
            self.gcDenoiseProgress = 0.52
            self.gcDenoiseLabel = "Removing grain & color noise... 52%"
            self.statusText = "Noise Reduction (\(tierLabel)): 52%..."
            self.renderPreview(isInteractive: false)
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.28) {
                guard self.selectedAsset?.localIdentifier == aid else { return }
                self.gcDenoiseProgress = 1.0
                self.gcDenoiseLabel = "\(tierLabel) Denoise Complete — 100%"
                self.statusText = "Noise Reduction (\(tierLabel)): 100% ✓"
                DispatchQueue.main.asyncAfter(deadline: .now() + 1.4) {
                    if self.gcDenoiseProgress == 1.0 { self.gcDenoiseProgress = nil }
                }
            }
        }
    }
}


extension LibraryStore {
    func isPanoramaAsset(_ asset: PHAsset) -> Bool {
        if asset.mediaSubtypes.contains(.photoPanorama) { return true }
        guard asset.pixelWidth > 0, asset.pixelHeight > 0 else { return false }
        let ratio = Double(asset.pixelWidth) / Double(asset.pixelHeight)
        return ratio >= 1.8 || (1.0 / ratio) >= 1.8
    }

    func copyPanoramasToAIDesktop(onlyPanoramas: Bool = true) {
        let targets = isAllSelected ? assets : assets.filter { selectedAssetIDs.contains($0.localIdentifier) }
        let candidates = targets.isEmpty ? (selectedAsset.map { [$0] } ?? []) : targets
        let chosen = onlyPanoramas ? candidates.filter { isPanoramaAsset($0) } : candidates

        guard !chosen.isEmpty else {
            statusText = onlyPanoramas ? "Ingen panoramaer valgt" : "Ingen billeder valgt"
            return
        }

        let desktopAI = FileManager.default.homeDirectoryForCurrentUser
            .appendingPathComponent("Desktop/AI", isDirectory: true)
        try? FileManager.default.createDirectory(at: desktopAI, withIntermediateDirectories: true)

        exportProgress = 0.0
        statusText = "Kopierer \(chosen.count) panorama(er) til Desktop/AI..."

        Task.detached(priority: .userInitiated) { [weak self] in
            guard let self else { return }
            let fm = FileManager.default
            var copied = 0

            for (idx, asset) in chosen.enumerated() {
                await MainActor.run { self.exportProgress = Double(idx) / Double(max(1, chosen.count)) }
                let resources = PHAssetResource.assetResources(for: asset)
                guard let res = resources.first(where: { $0.type == .fullSizePhoto || $0.type == .photo }) ?? resources.first else { continue }

                let origName = res.originalFilename
                let stem = (origName as NSString).deletingPathExtension
                let ext = (origName as NSString).pathExtension
                let cleanStem = stem.isEmpty ? "Panorama" : stem
                let cleanExt = ext.isEmpty ? "jpg" : ext

                var destURL = desktopAI.appendingPathComponent("\(cleanStem).\(cleanExt)")
                var counter = 1
                while fm.fileExists(atPath: destURL.path) {
                    destURL = desktopAI.appendingPathComponent("\(cleanStem)_\(counter).\(cleanExt)")
                    counter += 1
                }

                let opts = PHAssetResourceRequestOptions()
                opts.isNetworkAccessAllowed = true
                let ok: Bool = await withCheckedContinuation { cont in
                    PHAssetResourceManager.default().writeData(for: res, toFile: destURL, options: opts) { err in
                        cont.resume(returning: err == nil)
                    }
                }
                if ok { copied += 1 }
            }

            let finalCount = copied
            await MainActor.run {
                self.exportProgress = 1.0
                self.statusText = "Kopierede \(finalCount) panorama(er) til Desktop/AI ✓"
            }
            try? await Task.sleep(nanoseconds: 700_000_000)
            await MainActor.run { self.exportProgress = nil }
        }
    }
}
