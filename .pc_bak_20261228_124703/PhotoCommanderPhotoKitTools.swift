import Foundation
import Photos
import AppKit
import CoreImage
import ImageIO
import SQLite3

enum ApplePhotosKeywordReader {
    static func libraryDisplayName() -> String {
        photosDatabaseURL()?.deletingLastPathComponent().deletingLastPathComponent().deletingPathExtension().lastPathComponent ?? "Apple Photos"
    }

    private static let dbCacheLock = NSLock()
    nonisolated(unsafe) private static var cachedDBURL: URL?

    static func systemLibraryURL() -> URL? {
        photosDatabaseURL()?.deletingLastPathComponent().deletingLastPathComponent()
    }

    static func photosDatabaseURL() -> URL? {
        let fm = FileManager.default
        dbCacheLock.lock(); let cached = cachedDBURL; dbCacheLock.unlock()
        if let cached, fm.fileExists(atPath: cached.path) { return cached }

        // 1. Official macOS System Photo Library daemon setting (works for external & internal drives)
        if let sysPath = UserDefaults(suiteName: "com.apple.photolibraryd")?.string(forKey: "SystemLibraryPath") {
            let sysDB = URL(fileURLWithPath: sysPath).appendingPathComponent("database/Photos.sqlite")
            if fm.fileExists(atPath: sysDB.path) { storeDBURL(sysDB); return sysDB }
        }

        // 2. Photos.app last opened / default library path preference
        if let photosDefaults = UserDefaults(suiteName: "com.apple.Photos"),
           let lastPath = photosDefaults.string(forKey: "NSNavLastRootDirectory") ?? photosDefaults.string(forKey: "LastOpenedLibraryPath") {
            let expanded = (lastPath as NSString).expandingTildeInPath
            let candidate = expanded.hasSuffix(".photoslibrary")
                ? URL(fileURLWithPath: expanded).appendingPathComponent("database/Photos.sqlite")
                : nil
            if let c = candidate, fm.fileExists(atPath: c.path) { storeDBURL(c); return c }
        }

        // 3. Scan mounted internal/external drives under /Volumes (depth 1 & 2) and ~/Pictures, picking the largest/most recently modified active library
        var candidates: [URL] = []
        let pics = fm.homeDirectoryForCurrentUser.appendingPathComponent("Pictures")
        if let items = try? fm.contentsOfDirectory(at: pics, includingPropertiesForKeys: [.contentModificationDateKey], options: [.skipsHiddenFiles]) {
            candidates.append(contentsOf: items.filter { $0.pathExtension.lowercased() == "photoslibrary" })
        }
        if let vols = try? fm.contentsOfDirectory(at: URL(fileURLWithPath: "/Volumes"), includingPropertiesForKeys: nil, options: [.skipsHiddenFiles]) {
            for v in vols {
                if let items = try? fm.contentsOfDirectory(at: v, includingPropertiesForKeys: [.contentModificationDateKey], options: [.skipsHiddenFiles]) {
                    for item in items {
                        if item.pathExtension.lowercased() == "photoslibrary" {
                            candidates.append(item)
                        } else if (try? item.resourceValues(forKeys: [.isDirectoryKey]).isDirectory) == true,
                                  let subItems = try? fm.contentsOfDirectory(at: item, includingPropertiesForKeys: [.contentModificationDateKey], options: [.skipsHiddenFiles]) {
                            candidates.append(contentsOf: subItems.filter { $0.pathExtension.lowercased() == "photoslibrary" })
                        }
                    }
                }
            }
        }

        let validDBs = candidates
            .map { $0.appendingPathComponent("database/Photos.sqlite") }
            .filter { fm.fileExists(atPath: $0.path) }
            .sorted { a, b in
                let sa = (try? fm.attributesOfItem(atPath: a.path)[.size] as? Int64) ?? 0
                let sb = (try? fm.attributesOfItem(atPath: b.path)[.size] as? Int64) ?? 0
                if sa != sb { return sa > sb }
                let da = (try? fm.attributesOfItem(atPath: a.path)[.modificationDate] as? Date) ?? .distantPast
                let db = (try? fm.attributesOfItem(atPath: b.path)[.modificationDate] as? Date) ?? .distantPast
                return da > db
            }
        if let best = validDBs.first {
            storeDBURL(best)
            return best
        }
        return nil
    }

    private static func storeDBURL(_ url: URL) {
        dbCacheLock.lock(); cachedDBURL = url; dbCacheLock.unlock()
    }

    /// Call when the active Apple Photos library changes so smart-album / album queries
    /// do not keep reading the previously cached Photos.sqlite.
    static func invalidateCachedDBURL() {
        dbCacheLock.lock(); cachedDBURL = nil; dbCacheLock.unlock()
    }

    static func fetchAllAppleKeywords() -> [String] {
        guard let dbURL = photosDatabaseURL() else { return [] }
        var db: OpaquePointer?
        guard sqlite3_open_v2("file:" + (dbURL.path.addingPercentEncoding(withAllowedCharacters: .urlPathAllowed) ?? dbURL.path) + "?mode=ro&immutable=1", &db, SQLITE_OPEN_READONLY | SQLITE_OPEN_URI, nil) == SQLITE_OK else {
            if db != nil { sqlite3_close(db) }; return []
        }
        defer { sqlite3_close(db) }
        var stmt: OpaquePointer?
        var out: [String] = []
        if sqlite3_prepare_v2(db, "SELECT DISTINCT ZTITLE FROM ZKEYWORD WHERE ZTITLE IS NOT NULL AND TRIM(ZTITLE) != '' ORDER BY ZTITLE COLLATE NOCASE ASC", -1, &stmt, nil) == SQLITE_OK {
            while sqlite3_step(stmt) == SQLITE_ROW {
                if let cStr = sqlite3_column_text(stmt, 0) { out.append(String(cString: cStr)) }
            }
        }
        sqlite3_finalize(stmt)
        return out
    }


    static func findAlbumAssetJoinTable(db: OpaquePointer?) -> (table: String, albumCol: String, assetCol: String)? {
        var stmt: OpaquePointer?
        var tables: [String] = []
        if sqlite3_prepare_v2(db, "SELECT name FROM sqlite_master WHERE type='table' AND name GLOB 'Z_[0-9]*ASSETS'", -1, &stmt, nil) == SQLITE_OK {
            while sqlite3_step(stmt) == SQLITE_ROW {
                if let c = sqlite3_column_text(stmt, 0) {
                    tables.append(String(cString: c))
                }
            }
        }
        sqlite3_finalize(stmt)
        for tbl in tables {
            let num = tbl.dropFirst(2).replacingOccurrences(of: "ASSETS", with: "")
            guard !num.isEmpty, Int(num) != nil else { continue }
            var infoStmt: OpaquePointer?
            var cols: [String] = []
            if sqlite3_prepare_v2(db, "PRAGMA table_info(\(tbl))", -1, &infoStmt, nil) == SQLITE_OK {
                while sqlite3_step(infoStmt) == SQLITE_ROW {
                    if let c = sqlite3_column_text(infoStmt, 1) {
                        cols.append(String(cString: c))
                    }
                }
            }
            sqlite3_finalize(infoStmt)
            // Z_34ASSETS carries Z_34ALBUMS, Z_3ASSETS and Z_FOK_3ASSETS. Taking the first
            // "ASSETS" column picked Z_FOK_3ASSETS on some tables and the table-name column on
            // others, so the query failed to prepare. Only accept Z_<digits>ASSETS.
            let assetCandidates = cols.filter { c in
                guard c.hasPrefix("Z_"), c.hasSuffix("ASSETS") else { return false }
                let mid = c.dropFirst(2).dropLast(6)
                return !mid.isEmpty && mid.allSatisfy { $0.isNumber }
            }
            if let albumCol = cols.first(where: { $0.hasSuffix("ALBUMS") }),
               let assetCol = assetCandidates.first {
                return (tbl, albumCol, assetCol)
            }
        }
        return nil
    }

    static func assetUUIDsInAnyAlbum() -> Set<String>? {
        guard let dbURL = photosDatabaseURL() else { return nil }
        var db: OpaquePointer?
        guard sqlite3_open_v2("file:" + (dbURL.path.addingPercentEncoding(withAllowedCharacters: .urlPathAllowed) ?? dbURL.path) + "?mode=ro", &db, SQLITE_OPEN_READONLY | SQLITE_OPEN_URI, nil) == SQLITE_OK else {
            if db != nil { sqlite3_close(db) }; return nil
        }
        defer { sqlite3_close(db) }
        sqlite3_busy_timeout(db, 500)
        guard let join = findAlbumAssetJoinTable(db: db) else { return nil }
        var uuids: Set<String> = []
        var stmt: OpaquePointer?
        let q = "SELECT DISTINCT a.ZUUID FROM ZASSET a JOIN \(join.table) j ON j.\(join.assetCol) = a.Z_PK JOIN ZGENERICALBUM al ON al.Z_PK = j.\(join.albumCol) WHERE al.ZKIND IN (2, 1510) AND al.ZTRASHEDSTATE = 0 AND a.ZUUID IS NOT NULL"
        if sqlite3_prepare_v2(db, q, -1, &stmt, nil) == SQLITE_OK {
            while sqlite3_step(stmt) == SQLITE_ROW {
                if let cStr = sqlite3_column_text(stmt, 0) { uuids.insert(String(cString: cStr).uppercased()) }
            }
            sqlite3_finalize(stmt)
            return uuids
        } else if stmt != nil {
            sqlite3_finalize(stmt)
        }
        return nil
    }

    static func assetsNotInAnyAlbumIDs() -> [String]? {
        guard let dbURL = photosDatabaseURL() else { return nil }
        var db: OpaquePointer?
        guard sqlite3_open_v2("file:" + (dbURL.path.addingPercentEncoding(withAllowedCharacters: .urlPathAllowed) ?? dbURL.path) + "?mode=ro", &db, SQLITE_OPEN_READONLY | SQLITE_OPEN_URI, nil) == SQLITE_OK else {
            if db != nil { sqlite3_close(db) }; return nil
        }
        defer { sqlite3_close(db) }
        sqlite3_busy_timeout(db, 500)
        guard let join = findAlbumAssetJoinTable(db: db) else { return nil }
        // Live read-only connection (WAL-aware, no immutable=1): sees album moves immediately,
        // unlike immutable snapshots, and runs in ~50 ms instead of scanning all albums via PhotoKit.
        let sql = "SELECT ZUUID FROM ZASSET WHERE ZTRASHEDSTATE = 0 AND ZHIDDEN = 0 AND ZUUID IS NOT NULL AND Z_PK NOT IN (SELECT j.\(join.assetCol) FROM \(join.table) j JOIN ZGENERICALBUM g ON g.Z_PK = j.\(join.albumCol) WHERE g.ZKIND IN (2, 1510) AND g.ZTRASHEDSTATE = 0)"
        var stmt: OpaquePointer?
        guard sqlite3_prepare_v2(db, sql, -1, &stmt, nil) == SQLITE_OK else {
            if stmt != nil { sqlite3_finalize(stmt) }; return nil
        }
        defer { sqlite3_finalize(stmt) }
        var out: [String] = []
        while sqlite3_step(stmt) == SQLITE_ROW {
            if let c = sqlite3_column_text(stmt, 0) { out.append(String(cString: c) + "/L0/001") }
        }
        return out
    }

    /// Opens the Photos database read-only, for the content queries below.
    private static func withReadOnlyDB<T>(_ body: (OpaquePointer) -> T, fallback: T) -> T {
        guard let dbURL = photosDatabaseURL() else { return fallback }
        var db: OpaquePointer?
        guard sqlite3_open_v2("file:" + (dbURL.path.addingPercentEncoding(withAllowedCharacters: .urlPathAllowed) ?? dbURL.path) + "?mode=ro", &db, SQLITE_OPEN_READONLY | SQLITE_OPEN_URI, nil) == SQLITE_OK,
              let db else { if db != nil { sqlite3_close(db) }; return fallback }
        defer { sqlite3_close(db) }
        sqlite3_busy_timeout(db, 500)
        return body(db)
    }

    /// Assets whose caption / description text contains `text` (the field you type under the
    /// info button in Photos). Asset-side descriptions and the PhotoCommander-migrated ones both count.
    static func assetsMatchingCaption(_ text: String) -> Set<String> {
        let needle = text.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        guard !needle.isEmpty else { return [] }
        return withReadOnlyDB({ db in
            var out: Set<String> = []
            let sql = """
            SELECT DISTINCT a.ZUUID FROM ZASSET a
            LEFT JOIN ZADDITIONALASSETATTRIBUTES aa ON aa.ZASSET = a.Z_PK
            LEFT JOIN ZASSETDESCRIPTION d1 ON d1.ZASSETATTRIBUTES = aa.Z_PK
            LEFT JOIN ZASSETDESCRIPTION d2 ON d2.ZASSETATTRIBUTES = a.Z_PK
            WHERE (LOWER(COALESCE(d1.ZLONGDESCRIPTION,'')) LIKE ?
                OR LOWER(COALESCE(d2.ZLONGDESCRIPTION,'')) LIKE ?
                OR LOWER(COALESCE(aa.ZTITLE,'')) LIKE ?
                OR LOWER(COALESCE(a.ZFILENAME,'')) LIKE ?)
              AND a.ZUUID IS NOT NULL
            """
            var stmt: OpaquePointer?
            guard sqlite3_prepare_v2(db, sql, -1, &stmt, nil) == SQLITE_OK else { return out }
            defer { sqlite3_finalize(stmt) }
            let like = "%" + needle + "%"
            for i in 1...4 { sqlite3_bind_text(stmt, Int32(i), (like as NSString).utf8String, -1, nil) }
            while sqlite3_step(stmt) == SQLITE_ROW {
                if let c = sqlite3_column_text(stmt, 0) { out.insert(String(cString: c).uppercased()) }
            }
            return out
        }, fallback: [])
    }

    /// The distinct caption texts in the library, newest-shortest first, so the UI can offer
    /// real suggestions instead of a blind text box.
    static func fetchAllCaptions(limit: Int = 400) -> [String] {
        withReadOnlyDB({ db in
            var out: [String] = []
            let sql = """
            SELECT DISTINCT TRIM(d.ZLONGDESCRIPTION) AS cap FROM ZASSETDESCRIPTION d
            WHERE d.ZLONGDESCRIPTION IS NOT NULL AND LENGTH(TRIM(d.ZLONGDESCRIPTION)) BETWEEN 2 AND 60
            ORDER BY cap LIMIT ?
            """
            var stmt: OpaquePointer?
            guard sqlite3_prepare_v2(db, sql, -1, &stmt, nil) == SQLITE_OK else { return out }
            defer { sqlite3_finalize(stmt) }
            sqlite3_bind_int(stmt, 1, Int32(limit))
            while sqlite3_step(stmt) == SQLITE_ROW {
                if let c = sqlite3_column_text(stmt, 0) { out.append(String(cString: c)) }
            }
            return out
        }, fallback: [])
    }

    /// Assets that carry Apple's People & Pets face grouping for someone whose name contains `text`.
    /// This is the same data that shows up as a named person in Photos.
    static func assetsMatchingApplePersonOrPet(_ text: String) -> Set<String> {
        let needle = text.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        guard !needle.isEmpty else { return [] }
        return withReadOnlyDB({ db in
            var out: Set<String> = []
            let sql = """
            SELECT DISTINCT a.ZUUID FROM ZASSET a
            JOIN ZDETECTEDFACE f ON COALESCE(f.ZASSETFORFACE, f.ZASSETFORTORSO) = a.Z_PK
            JOIN ZPERSON p ON p.Z_PK = COALESCE(f.ZPERSONFORFACE, f.ZPERSONFORTORSO)
            WHERE LOWER(COALESCE(p.ZDISPLAYNAME, p.ZFULLNAME, '')) LIKE ?
              AND a.ZUUID IS NOT NULL AND COALESCE(f.ZHIDDEN,0) = 0
            """
            var stmt: OpaquePointer?
            guard sqlite3_prepare_v2(db, sql, -1, &stmt, nil) == SQLITE_OK else { return out }
            defer { sqlite3_finalize(stmt) }
            let like = "%" + needle + "%"
            sqlite3_bind_text(stmt, 1, (like as NSString).utf8String, -1, nil)
            while sqlite3_step(stmt) == SQLITE_ROW {
                if let c = sqlite3_column_text(stmt, 0) { out.insert(String(cString: c).uppercased()) }
            }
            return out
        }, fallback: [])
    }

    /// Every asset's Apple keywords in one pass, keyed by Photos UUID (36 chars).
    /// The app used to read keywords only from its own sidecar files, so the 17,314 photos
    /// that carry keywords in Photos — Horses, Tyrkiet, Rikke, Animal, 2016 … — matched nothing.
    static func findKeywordJoinTable(db: OpaquePointer?) -> (table: String, attrCol: String, kwCol: String)? {
        var stmt: OpaquePointer?
        var tables: [String] = []
        if sqlite3_prepare_v2(db, "SELECT name FROM sqlite_master WHERE type='table' AND name GLOB 'Z_[0-9]*KEYWORDS'", -1, &stmt, nil) == SQLITE_OK {
            while sqlite3_step(stmt) == SQLITE_ROW {
                if let c = sqlite3_column_text(stmt, 0) { tables.append(String(cString: c)) }
            }
        }
        sqlite3_finalize(stmt)
        for tbl in tables {
            var info: OpaquePointer?; var cols: [String] = []
            if sqlite3_prepare_v2(db, "PRAGMA table_info(\(tbl))", -1, &info, nil) == SQLITE_OK {
                while sqlite3_step(info) == SQLITE_ROW {
                    if let c = sqlite3_column_text(info, 1) { cols.append(String(cString: c)) }
                }
            }
            sqlite3_finalize(info)
            if let attrCol = cols.first(where: { $0.hasSuffix("ASSETATTRIBUTES") }),
               let kwCol = cols.first(where: { $0.hasPrefix("Z_") && $0.hasSuffix("KEYWORDS") && !$0.contains("FOK") }) {
                return (tbl, attrCol, kwCol)
            }
        }
        return nil
    }

    static func allAssetKeywordsByUUID() -> [String: [String]] {
        withReadOnlyDB({ db in
            guard let j = findKeywordJoinTable(db: db) else { return [:] }
            var out: [String: [String]] = [:]
            let sql = "SELECT a.ZUUID, k.ZTITLE FROM ZASSET a JOIN ZADDITIONALASSETATTRIBUTES aa ON aa.ZASSET = a.Z_PK JOIN \(j.table) j ON j.\(j.attrCol) = aa.Z_PK JOIN ZKEYWORD k ON k.Z_PK = j.\(j.kwCol) WHERE a.ZUUID IS NOT NULL AND k.ZTITLE IS NOT NULL"
            var stmt: OpaquePointer?
            guard sqlite3_prepare_v2(db, sql, -1, &stmt, nil) == SQLITE_OK else { return out }
            defer { sqlite3_finalize(stmt) }
            while sqlite3_step(stmt) == SQLITE_ROW {
                guard let u = sqlite3_column_text(stmt, 0), let k = sqlite3_column_text(stmt, 1) else { continue }
                let kw = String(cString: k).trimmingCharacters(in: .whitespacesAndNewlines)
                if !kw.isEmpty { out[String(cString: u).uppercased(), default: []].append(kw) }
            }
            return out
        }, fallback: [:])
    }

    /// The per-photo title Apple keeps (Photos' title field), also keyword-searchable.
    static func allAssetTitlesByUUID() -> [String: String] {
        withReadOnlyDB({ db in
            var out: [String: String] = [:]
            let sql = """
            SELECT a.ZUUID, aa.ZTITLE FROM ZASSET a
            JOIN ZADDITIONALASSETATTRIBUTES aa ON aa.ZASSET = a.Z_PK
            WHERE a.ZUUID IS NOT NULL AND aa.ZTITLE IS NOT NULL AND TRIM(aa.ZTITLE) != ''
            """
            var stmt: OpaquePointer?
            guard sqlite3_prepare_v2(db, sql, -1, &stmt, nil) == SQLITE_OK else { return out }
            defer { sqlite3_finalize(stmt) }
            while sqlite3_step(stmt) == SQLITE_ROW {
                guard let u = sqlite3_column_text(stmt, 0), let ti = sqlite3_column_text(stmt, 1) else { continue }
                out[String(cString: u).uppercased()] = String(cString: ti)
            }
            return out
        }, fallback: [:])
    }

    /// Assets matching a typed content word, using the learned scene map.
    static func assetsMatchingSceneWords(_ word: String) -> Set<String> {
        let key = word.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        guard let ids = loadSceneMap()[key], !ids.isEmpty else { return [] }
        return assetsForSceneIdentifiers(ids)
    }

    /// Every name Apple's People & Pets has for this library, so a rule can pick a real one.
    static func fetchAllPersonNames() -> [String] {
        withReadOnlyDB({ db in
            var out: [String] = []
            let sql = """
            SELECT DISTINCT TRIM(COALESCE(p.ZDISPLAYNAME, p.ZFULLNAME, '')) AS nm FROM ZPERSON p
            WHERE nm != '' ORDER BY nm LIMIT 400
            """
            var stmt: OpaquePointer?
            guard sqlite3_prepare_v2(db, sql, -1, &stmt, nil) == SQLITE_OK else { return out }
            defer { sqlite3_finalize(stmt) }
            while sqlite3_step(stmt) == SQLITE_ROW {
                if let c = sqlite3_column_text(stmt, 0) { out.append(String(cString: c)) }
            }
            return out
        }, fallback: [])
    }

    /// Asset UUIDs whose Apple content classification includes scene `identifier`.
    /// `ZSCENECLASSIFICATION` holds ~2M rows of per-image scene/object identifiers with
    /// confidences; that is the "Objects & Scenes" index behind Photos' search.
    static func assetsForSceneIdentifiers(_ identifiers: [Int], minConfidence: Double = 0.3) -> Set<String> {
        guard !identifiers.isEmpty else { return [] }
        let list = identifiers.map(String.init).joined(separator: ",")
        return withReadOnlyDB({ db in
            var out: Set<String> = []
            let sql = """
            SELECT DISTINCT a.ZUUID FROM ZASSET a
            JOIN ZADDITIONALASSETATTRIBUTES aa ON aa.ZASSET = a.Z_PK
            JOIN ZSCENECLASSIFICATION sc ON sc.ZASSETATTRIBUTES = aa.Z_PK
            WHERE sc.ZSCENEIDENTIFIER IN (\(list)) AND sc.ZCONFIDENCE >= ?
              AND a.ZUUID IS NOT NULL
            """
            var stmt: OpaquePointer?
            guard sqlite3_prepare_v2(db, sql, -1, &stmt, nil) == SQLITE_OK else { return out }
            defer { sqlite3_finalize(stmt) }
            sqlite3_bind_double(stmt, 1, minConfidence)
            while sqlite3_step(stmt) == SQLITE_ROW {
                if let c = sqlite3_column_text(stmt, 0) { out.insert(String(cString: c).uppercased()) }
            }
            return out
        }, fallback: [])
    }

    /// Scene identifiers for the content names a user can type. Apple's database stores bare
    /// integers with no label table, so the mapping is learned from the photos themselves:
    /// for each searched word, Vision classifies the user's own photos and the scene ids that
    /// co-occur with that label are recorded. The result is cached on disk.
    static var sceneMapURL: URL {
        FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask).first!
            .appendingPathComponent("PhotoCommander/scene_map.json")
    }

    static func loadSceneMap() -> [String: [Int]] {
        guard let data = try? Data(contentsOf: sceneMapURL),
              let map = try? JSONDecoder().decode([String: [Int]].self, from: data) else { return [:] }
        return map
    }

    static func saveSceneMap(_ map: [String: [Int]]) {
        guard let data = try? JSONEncoder().encode(map) else { return }
        try? FileManager.default.createDirectory(at: sceneMapURL.deletingLastPathComponent(), withIntermediateDirectories: true)
        try? data.write(to: sceneMapURL, options: .atomic)
    }

    /// The content names this library can already answer, so the UI never offers a dead rule.
    static func availableSceneWords() -> [String] {
        loadSceneMap().keys.sorted()
    }

    /// Which scene identifiers belong to an asset, by its local identifier.
    static func sceneIdentifiers(forAsset localID: String) -> [Int] {
        let uuid = String(localID.prefix(36)).uppercased()
        return withReadOnlyDB({ db in
            var out: [Int] = []
            let sql = """
            SELECT sc.ZSCENEIDENTIFIER FROM ZASSET a
            JOIN ZADDITIONALASSETATTRIBUTES aa ON aa.ZASSET = a.Z_PK
            JOIN ZSCENECLASSIFICATION sc ON sc.ZASSETATTRIBUTES = aa.Z_PK
            WHERE a.ZUUID = ? AND sc.ZCONFIDENCE >= 0.3
            """
            var stmt: OpaquePointer?
            guard sqlite3_prepare_v2(db, sql, -1, &stmt, nil) == SQLITE_OK else { return out }
            defer { sqlite3_finalize(stmt) }
            sqlite3_bind_text(stmt, 1, (uuid as NSString).utf8String, -1, nil)
            while sqlite3_step(stmt) == SQLITE_ROW { out.append(Int(sqlite3_column_int(stmt, 0))) }
            return out
        }, fallback: [])
    }

    /// One DB open / one prepared statement for a whole batch (learnSceneWord used to reopen
    /// and rescan the library for each of up to 400 matched assets).
    static func sceneIdentifiers(forAssets localIDs: [String]) -> [String: [Int]] {
        guard !localIDs.isEmpty else { return [:] }
        let wanted = Set(localIDs.map { String($0.prefix(36)).uppercased() })
        return withReadOnlyDB({ db in
            var grouped: [String: [Int]] = [:]
            let sql = """
            SELECT a.ZUUID, sc.ZSCENEIDENTIFIER FROM ZASSET a
            JOIN ZADDITIONALASSETATTRIBUTES aa ON aa.ZASSET = a.Z_PK
            JOIN ZSCENECLASSIFICATION sc ON sc.ZASSETATTRIBUTES = aa.Z_PK
            WHERE sc.ZCONFIDENCE >= 0.3 AND a.ZUUID IS NOT NULL
            """
            var stmt: OpaquePointer?
            guard sqlite3_prepare_v2(db, sql, -1, &stmt, nil) == SQLITE_OK else { return [:] }
            defer { sqlite3_finalize(stmt) }
            while sqlite3_step(stmt) == SQLITE_ROW {
                guard let c = sqlite3_column_text(stmt, 0) else { continue }
                let uuid = String(cString: c).uppercased()
                guard wanted.contains(uuid) else { continue }
                grouped[uuid, default: []].append(Int(sqlite3_column_int(stmt, 1)))
            }
            var out: [String: [Int]] = [:]
            for id in localIDs { out[id] = grouped[String(id.prefix(36)).uppercased()] ?? [] }
            return out
        }, fallback: [:])
    }

    static func matchingAssetUUIDs(forKeyword keyword: String) -> Set<String> {
        let kw = keyword.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        guard !kw.isEmpty else { return [] }
        return Set(allAssetKeywordsByUUID().filter { $0.value.contains { $0.lowercased() == kw } }.keys)
    }
}

final class LivePhotoLibraryObserver: NSObject, PHPhotoLibraryChangeObserver {
    weak var store: LibraryStore?
    private var debounceTask: Task<Void, Never>?
    private var trackedAssetsFetch: PHFetchResult<PHAsset>
    private var trackedAlbumsFetch: PHFetchResult<PHCollection>

    init(store: LibraryStore) {
        self.store = store
        self.trackedAssetsFetch = PHAsset.fetchAssets(with: nil)
        self.trackedAlbumsFetch = PHCollectionList.fetchTopLevelUserCollections(with: nil)
        super.init()
        PHPhotoLibrary.shared().register(self)
    }

    deinit {
        PHPhotoLibrary.shared().unregisterChangeObserver(self)
    }

    func photoLibraryDidChange(_ changeInstance: PHChange) {
        ApplePhotosKeywordReader.invalidateCachedDBURL()
        LibraryStore.cachedInAnyAlbumIDs = nil
        var insertedIDs: [String] = []
        var removedIDs: [String] = []
        var changedIDs: [String] = []
        var albumsChanged = false

        if let assetDiff = changeInstance.changeDetails(for: trackedAssetsFetch) {
            trackedAssetsFetch = assetDiff.fetchResultAfterChanges
            if assetDiff.hasIncrementalChanges {
                insertedIDs = assetDiff.insertedObjects.map(\.localIdentifier)
                removedIDs = assetDiff.removedObjects.map(\.localIdentifier)
                changedIDs = assetDiff.changedObjects.map(\.localIdentifier)
            } else {
                albumsChanged = true
            }
        }
        if let albumDiff = changeInstance.changeDetails(for: trackedAlbumsFetch) {
            trackedAlbumsFetch = albumDiff.fetchResultAfterChanges
            if albumDiff.hasIncrementalChanges && (!albumDiff.insertedObjects.isEmpty || !albumDiff.removedObjects.isEmpty || !albumDiff.changedObjects.isEmpty) {
                albumsChanged = true
            }
        }

        guard !insertedIDs.isEmpty || !removedIDs.isEmpty || !changedIDs.isEmpty || albumsChanged else { return }
        debounceTask?.cancel()
        debounceTask = Task { @MainActor in
            try? await Task.sleep(nanoseconds: 350_000_000)
            guard !Task.isCancelled, let st = self.store, !st.isSaving else { return }
            st.handlePhotoLibrarySync(
                insertedIDs: insertedIDs,
                removedIDs: removedIDs,
                changedIDs: changedIDs,
                albumsChanged: albumsChanged
            )
        }
    }
}

extension LibraryStore {
    nonisolated func extractPortraitDisparity(from url: URL) -> CIImage? {
        guard let src = CGImageSourceCreateWithURL(url as CFURL, nil) else { return nil }
        let auxTypes = [kCGImageAuxiliaryDataTypeDisparity, kCGImageAuxiliaryDataTypeDepth]
        for t in auxTypes {
            if let info = CGImageSourceCopyAuxiliaryDataInfoAtIndex(src, 0, t) as? [AnyHashable: Any],
               let aux = try? AVDepthData(fromDictionaryRepresentation: info) {
                let converted = aux.converting(toDepthDataType: kCVPixelFormatType_DisparityFloat32)
                return CIImage(cvPixelBuffer: converted.depthDataMap)
            }
        }
        return nil
    }

    func shareSelectedAssets() {
        let targets = isAllSelected ? assets : assets.filter { selectedAssetIDs.contains($0.localIdentifier) }
        let list = targets.isEmpty ? (selectedAsset != nil ? [selectedAsset!] : []) : targets
        guard !list.isEmpty else { return }
        statusText = "Preparing \(list.count) photo(s) to share..."
        let tmpDir = FileManager.default.temporaryDirectory.appendingPathComponent("PhotoCommanderShare_\(UUID().uuidString)", isDirectory: true)
        try? FileManager.default.createDirectory(at: tmpDir, withIntermediateDirectories: true)
        let opts = PHImageRequestOptions()
        // Never force-download a cloud-only original for sharing; skip it instead.
        opts.isNetworkAccessAllowed = false
        opts.deliveryMode = .highQualityFormat
        let group = DispatchGroup()
        let resultLock = NSLock()
        var urls: [URL] = []
        var skipped = 0
        // At most 4 full-resolution requests in flight. The old loop fired one per photo
        // (50k for "All Photos"), retaining every data buffer and thrashing the disk.
        let slots = DispatchSemaphore(value: 4)
        for (idx, a) in list.enumerated() {
            group.enter()
            DispatchQueue.global(qos: .userInitiated).async {
                slots.wait()
                let done = DispatchSemaphore(value: 0)
                PHImageManager.default().requestImageDataAndOrientation(for: a, options: opts) { data, _, _, _ in
                    defer { done.signal(); slots.signal() }
                    guard let data else {
                        resultLock.lock(); skipped += 1; resultLock.unlock()
                        return
                    }
                    let rawName = (a.value(forKey: "filename") as? String) ?? "Photo_\(idx + 1).jpg"
                    let nsName = rawName as NSString
                    let stem = nsName.deletingPathExtension.isEmpty ? "Photo" : nsName.deletingPathExtension
                    let ext = nsName.pathExtension.isEmpty ? "jpg" : nsName.pathExtension
                    // Index suffix prevents overwriting another photo with the same filename.
                    let dst = tmpDir.appendingPathComponent("\(stem)_\(idx + 1).\(ext)")
                    do {
                        try data.write(to: dst, options: .withoutOverwriting)
                        resultLock.lock(); urls.append(dst); resultLock.unlock()
                    } catch {
                        resultLock.lock(); skipped += 1; resultLock.unlock()
                    }
                }
                done.wait()
                group.leave()
            }
        }
        group.notify(queue: .main) {
            guard !urls.isEmpty, let win = NSApp.keyWindow ?? NSApp.mainWindow, let view = win.contentView else {
                self.statusText = skipped > 0 ? "No local originals available to share (\(skipped) cloud-only skipped)" : "Nothing to share"
                return
            }
            let picker = NSSharingServicePicker(items: urls)
            picker.show(relativeTo: NSRect(x: view.bounds.midX, y: view.bounds.midY, width: 1, height: 1), of: view, preferredEdge: .minY)
            self.statusText = skipped > 0 ? "Ready to share \(urls.count) photo(s) (\(skipped) cloud-only skipped)" : "Ready to share \(urls.count) photo(s)"
        }
    }
}

extension LibraryStore {
    func exportUnmodifiedOriginals() {
        let targets = isAllSelected ? assets : assets.filter { selectedAssetIDs.contains($0.localIdentifier) }
        let list = targets.isEmpty ? (selectedAsset != nil ? [selectedAsset!] : []) : targets
        guard !list.isEmpty else { return }
        let panel = NSOpenPanel()
        panel.canChooseFiles = false
        panel.canChooseDirectories = true
        panel.canCreateDirectories = true
        panel.prompt = "Export Originals"
        guard panel.runModal() == .OK, let destDir = panel.url else { return }
        statusText = "Exporting \(list.count) original(s)..."
        let opts = PHAssetResourceRequestOptions()
        // Never force-download cloud-only originals; local-only export skips them.
        opts.isNetworkAccessAllowed = false
        Task.detached {
            let fm = FileManager.default
            var okCount = 0
            var skipped = 0
            for (idx, a) in list.enumerated() {
                let resources = PHAssetResource.assetResources(for: a)
                guard let res = resources.first(where: { $0.type == .photo || $0.type == .video || $0.type == .fullSizePhoto }) ?? resources.first else {
                    skipped += 1; continue
                }
                let nsName = res.originalFilename as NSString
                let stem = nsName.deletingPathExtension.isEmpty ? "Photo_\(idx + 1)" : nsName.deletingPathExtension
                let ext = nsName.pathExtension
                var dst = destDir.appendingPathComponent(ext.isEmpty ? stem : "\(stem).\(ext)")
                // Never overwrite an existing export; add a unique suffix instead.
                var suffix = 2
                while fm.fileExists(atPath: dst.path) {
                    dst = destDir.appendingPathComponent(ext.isEmpty ? "\(stem)_\(suffix)" : "\(stem)_\(suffix).\(ext)")
                    suffix += 1
                }
                let exported = await withCheckedContinuation { (cont: CheckedContinuation<Bool, Never>) in
                    PHAssetResourceManager.default().writeData(for: res, toFile: dst, options: opts) { err in
                        cont.resume(returning: err == nil)
                    }
                }
                if exported { okCount += 1 } else { skipped += 1 }
            }
            await MainActor.run {
                self.statusText = skipped > 0
                    ? "Exported \(okCount) local original(s) to \(destDir.lastPathComponent) (\(skipped) cloud-only/failed skipped)"
                    : "Exported \(okCount) original(s) to \(destDir.lastPathComponent)"
            }
        }
    }
}

extension LibraryStore {
    private func resolvedTargetAssets() -> [PHAsset] {
        let targets = isAllSelected ? assets : assets.filter { selectedAssetIDs.contains($0.localIdentifier) }
        return targets.isEmpty ? (selectedAsset != nil ? [selectedAsset!] : []) : targets
    }


    func toggleHiddenInApplePhotos() {
        let list = resolvedTargetAssets()
        guard let first = list.first else { return }
        let hide = !first.isHidden
        PHPhotoLibrary.shared().performChanges({
            for a in list { PHAssetChangeRequest(for: a).isHidden = hide }
        }) { ok, _ in
            Task { @MainActor in
                if ok {
                    self.loadAssets()
                    self.statusText = hide ? "Hidden \(list.count) photo(s)" : "Unhidden \(list.count) photo(s)"
                }
            }
        }
    }

    func revertSelectedToOriginalInApplePhotos() {
        let list = resolvedTargetAssets()
        guard !list.isEmpty else { return }
        PHPhotoLibrary.shared().performChanges({
            for a in list { PHAssetChangeRequest(for: a).revertAssetContentToOriginal() }
        }) { ok, _ in
            Task { @MainActor in
                if ok {
                    for a in list {
                        let safeID = a.localIdentifier.replacingOccurrences(of: "/", with: "_")
                        let appSup = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask).first!
                        try? FileManager.default.removeItem(at: SidecarFileStore.dir.appendingPathComponent("\(safeID).json"))
                        try? FileManager.default.removeItem(at: appSup.appendingPathComponent("PhotoCommander/sidecars/\(safeID).json"))
                        try? FileManager.default.removeItem(at: appSup.appendingPathComponent("PhotoCommander/Sidecars/\(safeID).json"))
                        GridThumbCache.shared.removeObject(forKey: a.localIdentifier as NSString)
                        try? FileManager.default.removeItem(at: GridThumbCache.diskURL(a.localIdentifier))
                    }
                    Self.cachedSidecarIndex = nil
                    self.loadAssets()
                    self.statusText = "Reverted \(list.count) photo(s) to original"
                }
            }
        }
    }

}
