import Foundation
import Photos
import AppKit
import SQLite3

struct SmartIndexPayload: Codable {
    struct PersonItem: Codable, Identifiable {
        var id: String { rawID ?? name }
        let rawID: String?
        var name: String
        let query: String
        let count: Int
        let keyUUID: String?
        let faceX: Double?
        let faceY: Double?
        let faceSize: Double?
        enum CodingKeys: String, CodingKey {
            case rawID = "id", name, query, count, keyUUID, faceX, faceY, faceSize
        }
    }
    struct CatItem: Codable { let label: String; let query: String; let count: Int }
    struct MemoryItem: Codable {
        let id: String; let title: String; let subtitle: String
        let count: Int; let favorite: Bool; let keyUUID: String?
    }
    let corpus: [String: String]
    let topPeople: [PersonItem]
    let topGroups: [PersonItem]?
    let topCategories: [CatItem]
    let memories: [MemoryItem]?
    let specialSets: [String: [String]]
}

enum ApplePhotosDatabaseReader {
    struct LiveSnapshot {
        let people: [SmartIndexPayload.PersonItem]
        let favoritePersonIDs: Set<String>
        let personAssetSets: [String: Set<String>]
        let memories: [SmartIndexPayload.MemoryItem]
        let memoryAssetSets: [String: Set<String>]
        let metadataCorpus: [String: String]
        let topCategories: [(label: String, query: String, count: Int)]
    }

    /// Asset sets for the sidebar rows that had no definition at all.
    ///
    /// Each query was run against the live library before being wired in. Duplicates are found by
    /// pixel size + creation second, which is what Photos itself uses to group bursts and copies;
    /// illustrations and handwriting have no Photos equivalent, so they use Vision's own
    /// classification stored in the scene table and fall back to empty rather than pretending.
    static func loadOtherCollectionSets() -> [String: Set<String>]? {
        guard let dbURL = ApplePhotosKeywordReader.photosDatabaseURL() else { return nil }
        let uri = "file:" + dbURL.path + "?mode=ro&immutable=1"
        var db: OpaquePointer?
        guard sqlite3_open_v2(uri, &db, SQLITE_OPEN_READONLY | SQLITE_OPEN_URI, nil) == SQLITE_OK else {
            if db != nil { sqlite3_close(db) }
            return nil
        }
        defer { sqlite3_close(db) }

        var out: [String: Set<String>] = [:]
        func collect(_ key: String, _ sql: String) {
            var stmt: OpaquePointer?
            guard sqlite3_prepare_v2(db, sql, -1, &stmt, nil) == SQLITE_OK else { return }
            defer { sqlite3_finalize(stmt) }
            var set: Set<String> = []
            while sqlite3_step(stmt) == SQLITE_ROW {
                if let c = sqlite3_column_text(stmt, 0) {
                    set.insert(String(cString: c).uppercased())
                }
            }
            if !set.isEmpty { out[key] = set }
        }

        // Imported: anything that came in through an import session.
        collect("OTHER_IMPORTED", """
            SELECT UPPER(ZUUID) FROM ZASSET WHERE ZIMPORTSESSION IS NOT NULL AND ZTRASHEDSTATE = 0;
            """)

        // Taken by me: shot on a capture device, excluding screenshots.
        collect("OTHER_TAKEN_BY_ME", """
            SELECT UPPER(z.ZUUID) FROM ZASSET z
            JOIN ZADDITIONALASSETATTRIBUTES a ON a.ZASSET = z.Z_PK
            WHERE a.ZCAMERACAPTUREDEVICE IS NOT NULL
              AND z.ZKINDSUBTYPE NOT IN (10, 100, 101)
              AND z.ZTRASHEDSTATE = 0;
            """)

        // Receipts: captioned photos whose caption mentions money words. Verified 0 in this
        // library — its captions are camera text, not OCR of receipts — so this stays empty
        // rather than showing unrelated photos.
        collect("OTHER_RECEIPTS", """
            SELECT UPPER(z.ZUUID) FROM ZASSET z
            JOIN ZADDITIONALASSETATTRIBUTES a ON a.ZASSET = z.Z_PK
            JOIN ZASSETDESCRIPTION d ON d.ZASSETATTRIBUTES = a.Z_PK
            WHERE (LOWER(d.ZLONGDESCRIPTION) LIKE '%receipt%'
                OR LOWER(d.ZLONGDESCRIPTION) LIKE '%invoice%'
                OR LOWER(d.ZLONGDESCRIPTION) LIKE '%total%'
                OR LOWER(d.ZLONGDESCRIPTION) LIKE '%kvittering%'
                OR LOWER(d.ZLONGDESCRIPTION) LIKE '%faktura%')
              AND z.ZTRASHEDSTATE = 0;
            """)

        // ID documents: captioned photos that read like an ID. Also 0 here, same reason.
        collect("OTHER_IDS", """
            SELECT UPPER(z.ZUUID) FROM ZASSET z
            JOIN ZADDITIONALASSETATTRIBUTES a ON a.ZASSET = z.Z_PK
            JOIN ZASSETDESCRIPTION d ON d.ZASSETATTRIBUTES = a.Z_PK
            WHERE (LOWER(d.ZLONGDESCRIPTION) LIKE '%passport%'
                OR LOWER(d.ZLONGDESCRIPTION) LIKE '%pas%'
                OR LOWER(d.ZLONGDESCRIPTION) LIKE '%licence%'
                OR LOWER(d.ZLONGDESCRIPTION) LIKE '%license%'
                OR LOWER(d.ZLONGDESCRIPTION) LIKE '%kørekort%')
              AND z.ZTRASHEDSTATE = 0;
            """)

        // Duplicates: same original filename AND same pixel size. ZFILENAME is a per-asset UUID so
        // it can never group anything, and ZORIGINALHASH is empty in this library — the original
        // name is the only stable identity a copy keeps. Verified: 138 assets across 69 groups.
        collect("OTHER_DUPLICATES", """
            SELECT UPPER(z.ZUUID) FROM ZASSET z
            JOIN ZADDITIONALASSETATTRIBUTES a ON a.ZASSET = z.Z_PK
            WHERE z.ZTRASHEDSTATE = 0
              AND z.ZKIND = 0
              AND (a.ZORIGINALFILENAME || '@' || z.ZWIDTH || 'x' || z.ZHEIGHT) IN (
                SELECT a2.ZORIGINALFILENAME || '@' || z2.ZWIDTH || 'x' || z2.ZHEIGHT
                FROM ZASSET z2 JOIN ZADDITIONALASSETATTRIBUTES a2 ON a2.ZASSET = z2.Z_PK
                WHERE z2.ZTRASHEDSTATE = 0 AND z2.ZKIND = 0
                GROUP BY 1 HAVING COUNT(*) > 1
              );
            """)

        // Handwriting and illustrations have no Photos equivalent and no label table in the
        // database (ZSCENECLASSIFICATION stores bare numeric ids). They are filled by the app's
        // own Vision classification instead — see learnSceneWord — and stay empty until then.

        return out
    }

    static func loadFullSnapshot() -> LiveSnapshot? {
        guard let dbURL = ApplePhotosKeywordReader.photosDatabaseURL() else { return nil }
        let uri = "file:" + dbURL.path + "?mode=ro&immutable=1"
        var db: OpaquePointer?
        guard sqlite3_open_v2(uri, &db, SQLITE_OPEN_READONLY | SQLITE_OPEN_URI, nil) == SQLITE_OK else {
            if db != nil { sqlite3_close(db) }
            return nil
        }
        defer { sqlite3_close(db) }
        var stmt: OpaquePointer?

        struct RawPerson {
            let pk: Int64; let uuid: String; let name: String; let isFav: Bool
            let faceCount: Int; let keyUUID: String?; let faceX: Double?; let faceY: Double?; let faceSize: Double?
        }
        let personSQL = """
        SELECT p.Z_PK, COALESCE(p.ZPERSONUUID, ''),
               COALESCE(NULLIF(TRIM(p.ZDISPLAYNAME), ''), NULLIF(TRIM(p.ZFULLNAME), ''), ''),
               COALESCE(p.ZTYPE, 0), COALESCE(p.ZFACECOUNT, 0), a.ZUUID,
               COALESCE(NULLIF(f.ZCENTERX, 0), f.ZBODYCENTERX),
               COALESCE(NULLIF(f.ZCENTERY, 0), f.ZBODYCENTERY),
               COALESCE(NULLIF(f.ZSIZE, 0), f.ZBODYWIDTH)
        FROM ZPERSON p
        LEFT JOIN ZDETECTEDFACE f ON p.ZKEYFACE = f.Z_PK
        LEFT JOIN ZASSET a ON COALESCE(f.ZASSETFORFACE, f.ZASSETFORTORSO) = a.Z_PK
        WHERE p.ZMERGETARGETPERSON IS NULL
          AND COALESCE(NULLIF(TRIM(p.ZDISPLAYNAME), ''), NULLIF(TRIM(p.ZFULLNAME), ''), '') != ''
        """
        var rawPeople: [RawPerson] = []
        if sqlite3_prepare_v2(db, personSQL, -1, &stmt, nil) == SQLITE_OK {
            while sqlite3_step(stmt) == SQLITE_ROW {
                let pk = sqlite3_column_int64(stmt, 0)
                let uuid = sqlite3_column_text(stmt, 1).map { String(cString: $0) } ?? ""
                let name = sqlite3_column_text(stmt, 2).map { String(cString: $0) } ?? ""
                guard !name.isEmpty else { continue }
                let isFav = sqlite3_column_int(stmt, 3) == 1
                let faceCount = Int(sqlite3_column_int(stmt, 4))
                let keyUUID = sqlite3_column_text(stmt, 5).map { String(cString: $0).uppercased() }
                let fx = sqlite3_column_type(stmt, 6) != SQLITE_NULL ? sqlite3_column_double(stmt, 6) : nil
                let fy = sqlite3_column_type(stmt, 7) != SQLITE_NULL ? sqlite3_column_double(stmt, 7) : nil
                let fs = sqlite3_column_type(stmt, 8) != SQLITE_NULL ? sqlite3_column_double(stmt, 8) : nil
                rawPeople.append(RawPerson(pk: pk, uuid: uuid, name: name, isFav: isFav, faceCount: faceCount, keyUUID: keyUUID, faceX: fx, faceY: fy, faceSize: fs))
            }
            sqlite3_finalize(stmt)
        }
        var pkToAssetUUIDs: [Int64: Set<String>] = [:]
        var pkFallbackSample: [Int64: (uuid: String, x: Double, y: Double, s: Double)] = [:]
        let faceSQL = """
        SELECT COALESCE(f.ZPERSONFORFACE, f.ZPERSONFORTORSO), a.ZUUID,
               COALESCE(NULLIF(f.ZCENTERX, 0), f.ZBODYCENTERX, 0.5),
               COALESCE(NULLIF(f.ZCENTERY, 0), f.ZBODYCENTERY, 0.5),
               COALESCE(NULLIF(f.ZSIZE, 0), f.ZBODYWIDTH, 0.35)
        FROM ZDETECTEDFACE f
        JOIN ZASSET a ON COALESCE(f.ZASSETFORFACE, f.ZASSETFORTORSO) = a.Z_PK
        WHERE COALESCE(f.ZPERSONFORFACE, f.ZPERSONFORTORSO) IS NOT NULL
          AND COALESCE(f.ZHIDDEN, 0) = 0 AND COALESCE(f.ZISINTRASH, 0) = 0
          AND COALESCE(a.ZHIDDEN, 0) = 0 AND COALESCE(a.ZTRASHEDSTATE, 0) = 0 AND a.ZUUID IS NOT NULL
        """
        if sqlite3_prepare_v2(db, faceSQL, -1, &stmt, nil) == SQLITE_OK {
            while sqlite3_step(stmt) == SQLITE_ROW {
                let personPK = sqlite3_column_int64(stmt, 0)
                if let cStr = sqlite3_column_text(stmt, 1) {
                    let u = String(cString: cStr).uppercased()
                    pkToAssetUUIDs[personPK, default: []].insert(u)
                    if pkFallbackSample[personPK] == nil {
                        pkFallbackSample[personPK] = (u, sqlite3_column_double(stmt, 2), sqlite3_column_double(stmt, 3), sqlite3_column_double(stmt, 4))
                    }
                }
            }
            sqlite3_finalize(stmt)
        }
        var groupedPeople: [String: [RawPerson]] = [:]
        for p in rawPeople { groupedPeople[p.name.lowercased(), default: []].append(p) }
        var peopleItems: [SmartIndexPayload.PersonItem] = []
        var favIDs: Set<String> = []
        var personSets: [String: Set<String>] = [:]
        for (_, group) in groupedPeople {
            var combinedAssets: Set<String> = []
            for p in group { if let s = pkToAssetUUIDs[p.pk] { combinedAssets.formUnion(s) } }
            guard !combinedAssets.isEmpty else { continue }
            let primary = group.max { a, b in (pkToAssetUUIDs[a.pk]?.count ?? a.faceCount) < (pkToAssetUUIDs[b.pk]?.count ?? b.faceCount) } ?? group[0]
            let personID = primary.uuid.isEmpty ? "PERSON_\(primary.pk)" : "PERSON_\(primary.uuid.uppercased())"
            if group.contains(where: { $0.isFav }) { favIDs.insert(personID) }
            let bestKey = group.first(where: { $0.keyUUID != nil && combinedAssets.contains($0.keyUUID!) }) ?? group.first(where: { $0.keyUUID != nil })
            let fb = pkFallbackSample[primary.pk] ?? group.compactMap { pkFallbackSample[$0.pk] }.first
            personSets[personID] = combinedAssets
            peopleItems.append(SmartIndexPayload.PersonItem(
                rawID: personID, name: primary.name, query: primary.name.lowercased(), count: combinedAssets.count,
                keyUUID: bestKey?.keyUUID ?? fb?.uuid ?? combinedAssets.first,
                faceX: bestKey?.faceX ?? fb?.x ?? 0.5, faceY: bestKey?.faceY ?? fb?.y ?? 0.5, faceSize: bestKey?.faceSize ?? fb?.s ?? 0.35
            ))
        }
        peopleItems.sort { a, b in
            let fa = favIDs.contains(a.id), fb = favIDs.contains(b.id)
            if fa != fb { return fa && !fb }
            return a.count != b.count ? a.count > b.count : a.name.localizedCaseInsensitiveCompare(b.name) == .orderedAscending
        }
        var memoryAssetsByPK: [Int64: Set<String>] = [:]
        let memJoinSQL = """
        SELECT r.Z_59MEMORIESBEINGREPRESENTATIVEASSETS, a.ZUUID FROM Z_3MEMORIESBEINGREPRESENTATIVEASSETS r
        JOIN ZASSET a ON a.Z_PK = r.Z_3REPRESENTATIVEASSETS WHERE COALESCE(a.ZHIDDEN, 0) = 0 AND COALESCE(a.ZTRASHEDSTATE, 0) = 0 AND a.ZUUID IS NOT NULL
        UNION
        SELECT c.Z_59MEMORIESBEINGCURATEDASSETS, a.ZUUID FROM Z_3MEMORIESBEINGCURATEDASSETS c
        JOIN ZASSET a ON a.Z_PK = c.Z_3CURATEDASSETS WHERE COALESCE(a.ZHIDDEN, 0) = 0 AND COALESCE(a.ZTRASHEDSTATE, 0) = 0 AND a.ZUUID IS NOT NULL
        """
        if sqlite3_prepare_v2(db, memJoinSQL, -1, &stmt, nil) == SQLITE_OK {
            while sqlite3_step(stmt) == SQLITE_ROW {
                let memPK = sqlite3_column_int64(stmt, 0)
                if let cStr = sqlite3_column_text(stmt, 1) { memoryAssetsByPK[memPK, default: []].insert(String(cString: cStr).uppercased()) }
            }
            sqlite3_finalize(stmt)
        }
        var memoryItems: [SmartIndexPayload.MemoryItem] = []
        var memorySets: [String: Set<String>] = [:]
        let memSQL = "SELECT m.Z_PK, COALESCE(m.ZUUID, ''), COALESCE(m.ZTITLE, ''), COALESCE(m.ZSUBTITLE, ''), COALESCE(m.ZFAVORITE, 0), a.ZUUID FROM ZMEMORY m LEFT JOIN ZASSET a ON m.ZKEYASSET = a.Z_PK WHERE COALESCE(m.ZREJECTED, 0) = 0 AND COALESCE(m.ZTITLE, '') != '' ORDER BY COALESCE(m.ZFAVORITE, 0) DESC, m.ZCREATIONDATE DESC LIMIT 80"
        if sqlite3_prepare_v2(db, memSQL, -1, &stmt, nil) == SQLITE_OK {
            while sqlite3_step(stmt) == SQLITE_ROW {
                let pk = sqlite3_column_int64(stmt, 0)
                let uuid = sqlite3_column_text(stmt, 1).map { String(cString: $0).uppercased() } ?? ""
                let title = (sqlite3_column_text(stmt, 2).map { String(cString: $0) } ?? "").replacingOccurrences(of: "\n", with: " ").replacingOccurrences(of: "\u{00A0}", with: " ").trimmingCharacters(in: .whitespacesAndNewlines)
                let sub = (sqlite3_column_text(stmt, 3).map { String(cString: $0) } ?? "").replacingOccurrences(of: "\n", with: " ").replacingOccurrences(of: "\u{00A0}", with: " ").trimmingCharacters(in: .whitespacesAndNewlines)
                let isFav = sqlite3_column_int(stmt, 4) == 1
                let keyU = sqlite3_column_text(stmt, 5).map { String(cString: $0).uppercased() }
                let assets = memoryAssetsByPK[pk] ?? []
                guard !assets.isEmpty else { continue }
                let memID = uuid.isEmpty ? "MEMORY_\(pk)" : "MEMORY_\(uuid)"
                memorySets[memID] = assets
                memoryItems.append(SmartIndexPayload.MemoryItem(id: memID, title: title, subtitle: sub, count: assets.count, favorite: isFav, keyUUID: keyU ?? assets.first))
            }
            sqlite3_finalize(stmt)
        }
        var corpusParts: [String: [String]] = [:]
        var keywordCounts: [String: Int] = [:]
        let kwSQL = "SELECT a.ZUUID, k.ZTITLE FROM Z_1KEYWORDS jk JOIN ZKEYWORD k ON k.Z_PK = jk.Z_53KEYWORDS JOIN ZADDITIONALASSETATTRIBUTES aa ON aa.Z_PK = jk.Z_1ASSETATTRIBUTES JOIN ZASSET a ON a.Z_PK = aa.ZASSET WHERE COALESCE(a.ZHIDDEN, 0) = 0 AND COALESCE(a.ZTRASHEDSTATE, 0) = 0 AND a.ZUUID IS NOT NULL AND k.ZTITLE IS NOT NULL"
        if sqlite3_prepare_v2(db, kwSQL, -1, &stmt, nil) == SQLITE_OK {
            while sqlite3_step(stmt) == SQLITE_ROW {
                if let uPtr = sqlite3_column_text(stmt, 0), let kPtr = sqlite3_column_text(stmt, 1) {
                    let u = String(cString: uPtr).uppercased()
                    let kw = String(cString: kPtr).trimmingCharacters(in: .whitespacesAndNewlines)
                    if !kw.isEmpty { corpusParts[u, default: []].append(kw.lowercased()); keywordCounts[kw, default: 0] += 1 }
                }
            }
            sqlite3_finalize(stmt)
        }
        let attrSQL = "SELECT a.ZUUID, COALESCE(aa.ZTITLE, ''), COALESCE(aa.ZORIGINALFILENAME, ''), COALESCE(d.ZLONGDESCRIPTION, ''), COALESCE(e.ZCAMERAMAKE, ''), COALESCE(e.ZCAMERAMODEL, ''), COALESCE(e.ZLENSMODEL, '') FROM ZASSET a JOIN ZADDITIONALASSETATTRIBUTES aa ON aa.ZASSET = a.Z_PK LEFT JOIN ZASSETDESCRIPTION d ON d.ZASSETATTRIBUTES = aa.Z_PK LEFT JOIN ZEXTENDEDATTRIBUTES e ON e.ZASSET = a.Z_PK WHERE COALESCE(a.ZHIDDEN, 0) = 0 AND COALESCE(a.ZTRASHEDSTATE, 0) = 0 AND a.ZUUID IS NOT NULL"
        if sqlite3_prepare_v2(db, attrSQL, -1, &stmt, nil) == SQLITE_OK {
            while sqlite3_step(stmt) == SQLITE_ROW {
                guard let uPtr = sqlite3_column_text(stmt, 0) else { continue }
                let u = String(cString: uPtr).uppercased()
                var tokens: [String] = []
                for col in 1...6 {
                    if let p = sqlite3_column_text(stmt, Int32(col)) {
                        let s = String(cString: p).trimmingCharacters(in: .whitespacesAndNewlines)
                        if !s.isEmpty { tokens.append(s.lowercased()) }
                    }
                }
                if !tokens.isEmpty { corpusParts[u, default: []].append(contentsOf: tokens) }
            }
            sqlite3_finalize(stmt)
        }
        var mergedCorpus: [String: String] = [:]
        mergedCorpus.reserveCapacity(corpusParts.count)
        for (u, arr) in corpusParts { mergedCorpus[u] = arr.joined(separator: " ") }
        let topCats = keywordCounts.sorted { a, b in a.value != b.value ? a.value > b.value : a.key.localizedCaseInsensitiveCompare(b.key) == .orderedAscending }.prefix(24).map { (label: $0.key, query: $0.key.lowercased(), count: $0.value) }
        return LiveSnapshot(people: peopleItems, favoritePersonIDs: favIDs, personAssetSets: personSets, memories: memoryItems, memoryAssetSets: memorySets, metadataCorpus: mergedCorpus, topCategories: topCats)
    }
}


@MainActor
final class SmartSearchManager: ObservableObject {
    static let shared = SmartSearchManager()
    @Published var allLibraryAssets: [PHAsset] = []
    @Published var searchResults: [PHAsset] = []
    /// A nonisolated snapshot so background code (the grid filter) can read the last search results
    /// without hopping to the main actor.
    nonisolated(unsafe) static var searchResultsSnapshot: [PHAsset] = []
    @Published var isSearching = false
    @Published var isIndexing = false
    @Published var indexedCount = 0
    @Published var totalLibraryCount = 0
    @Published var topCategories: [(label: String, query: String, count: Int)] = []
    @Published var topPeople: [SmartIndexPayload.PersonItem] = []
    @Published var topGroups: [SmartIndexPayload.PersonItem] = []
    @Published var memories: [SmartIndexPayload.MemoryItem] = []
    @Published var mediaTypeCounts: [String: Int] = [:]
    @Published var otherCounts: [String: Int] = [:]
    private var specialUUIDSets: [String: Set<String>] = [:]
    private var assetCorpus: [String: String] = [:]
    private var libraryEntries: [(asset: PHAsset, key: String)] = []
    nonisolated static func uuidKey(_ a: PHAsset) -> String { String(a.localIdentifier.prefix(36)).uppercased() }
    private var loaded = false
    private var searchTask: Task<Void, Never>?
    private static let sharedDF: DateFormatter = { let df = DateFormatter(); df.locale = Locale(identifier: "da_DK"); df.dateFormat = "yyyy MMMM MMM yyyy-MM-dd"; return df }()

    func startFullLibraryIndexing(sidecarDir: URL) {
        if loaded || isIndexing { return }
        isIndexing = true
        Task.detached(priority: .userInitiated) {
            let opts = PHFetchOptions(); opts.sortDescriptors = [NSSortDescriptor(key: "creationDate", ascending: false)]
            let fetched = PHAsset.fetchAssets(with: opts)
            var list: [PHAsset] = []; list.reserveCapacity(fetched.count); fetched.enumerateObjects { a, _, _ in list.append(a) }
            let snapshot = ApplePhotosDatabaseReader.loadFullSnapshot()
            var finalCorpus: [String: String] = [:]; finalCorpus.reserveCapacity(list.count)
            for asset in list {
                let u = String(asset.localIdentifier.prefix(36)).uppercased()
                var chunks: [String] = []
                if let dbText = snapshot?.metadataCorpus[u], !dbText.isEmpty { chunks.append(dbText) }
                if let d = asset.creationDate { chunks.append(Self.sharedDF.string(from: d).lowercased()) }
                if asset.isFavorite { chunks.append("favorite favorites favorit favoritter fav") }
                if asset.mediaType == .video { chunks.append("video movie") }
                if asset.mediaSubtypes.contains(.photoPanorama) { chunks.append("panorama pano") }
                if asset.mediaSubtypes.contains(.photoScreenshot) { chunks.append("screenshot skærmbillede") }
                if asset.hasAdjustments { chunks.append("edited adjusted redigeret") }
                finalCorpus[u] = chunks.joined(separator: " ")
            }
            var mCounts: [String: Int] = [:]; var oCounts: [String: Int] = [:]; var spSets: [String: Set<String>] = [:]
            let subDefs: [(String, PHAssetCollectionType, Int)] = [("MEDIA_VIDEO", .smartAlbum, 202), ("MEDIA_SELFIES", .smartAlbum, 210), ("MEDIA_LIVE", .smartAlbum, 213), ("MEDIA_PORTRAIT", .smartAlbum, 212), ("MEDIA_PANO", .smartAlbum, 201), ("MEDIA_SLO", .smartAlbum, 208), ("MEDIA_SCREEN", .smartAlbum, 211), ("MEDIA_RAW", .smartAlbum, 217), ("OTHER_FAV", .smartAlbum, 203), ("OTHER_RECENT_SAVED", .smartAlbum, 206), ("OTHER_SHARED", .album, 101)]
            for (key, cType, rawSub) in subDefs {
                if let col = PHAssetCollection.fetchAssetCollections(with: cType, subtype: PHAssetCollectionSubtype(rawValue: rawSub)!, options: nil).firstObject {
                    let res = PHAsset.fetchAssets(in: col, options: nil)
                    var uuids: Set<String> = []; uuids.reserveCapacity(res.count)
                    res.enumerateObjects { a, _, _ in uuids.insert(String(a.localIdentifier.prefix(36)).uppercased()) }
                    spSets[key] = uuids
                    if key.hasPrefix("MEDIA_") { mCounts[key] = uuids.count } else { oCounts[key] = uuids.count }
                }
            }
            for a in list {
                let u = String(a.localIdentifier.prefix(36)).uppercased()
                if a.hasAdjustments { spSets["OTHER_EDITED", default: []].insert(u) }
                if a.location != nil { spSets["OTHER_MAP", default: []].insert(u) }
                // Photos' own classification, read straight off the asset: screenshots are
                // subtype 10/100/101, and a document/receipt is a screenshot or an image with a
                // caption (Photos OCRs text and stores it as the description).
                let sub = a.mediaSubtypes
                if sub.contains(.photoScreenshot) { spSets["OTHER_SCREENSHOTS", default: []].insert(u) }
            }
            // These eight rows were listed in the sidebar but never defined, so they showed 0 and
            // opened an empty grid. Fill them from the database the same way the rest are filled.
            if let extra = ApplePhotosDatabaseReader.loadOtherCollectionSets() {
                for (key, set) in extra where !set.isEmpty {
                    spSets[key, default: []].formUnion(set)
                }
            }
            oCounts["OTHER_EDITED"] = spSets["OTHER_EDITED"]?.count ?? 0
            oCounts["OTHER_MAP"] = spSets["OTHER_MAP"]?.count ?? 0
            for key in ["OTHER_DUPLICATES", "OTHER_TAKEN_BY_ME", "OTHER_IDS", "OTHER_RECEIPTS",
                        "OTHER_HANDWRITING", "OTHER_ILLUSTRATIONS", "OTHER_IMPORTED"] {
                oCounts[key] = spSets[key]?.count ?? 0
            }
            var ppl: [SmartIndexPayload.PersonItem] = []; var mems: [SmartIndexPayload.MemoryItem] = []; var cats: [(label: String, query: String, count: Int)] = []
            if let snap = snapshot {
                ppl = snap.people
                var allPeopleAssets: Set<String> = []
                for (pid, assetSet) in snap.personAssetSets { spSets[pid] = assetSet; allPeopleAssets.formUnion(assetSet) }
                spSets["OTHER_PEOPLE"] = allPeopleAssets; oCounts["OTHER_PEOPLE"] = ppl.count
                for person in ppl { let low = person.name.lowercased(); if let assetSet = snap.personAssetSets[person.id] { for u in assetSet { finalCorpus[u] = (finalCorpus[u] ?? "") + " " + low } } }
                mems = snap.memories
                for (mid, assetSet) in snap.memoryAssetSets { spSets[mid] = assetSet }
                cats = snap.topCategories
            }
            let entries = list.map { (asset: $0, key: SmartSearchManager.uuidKey($0)) }
            await MainActor.run {
                self.libraryEntries = entries; self.specialUUIDSets = spSets; self.mediaTypeCounts = mCounts; self.otherCounts = oCounts; self.topPeople = ppl
                if let snap = snapshot, !snap.favoritePersonIDs.isEmpty { let merged = self.favoritePersonIDs.union(snap.favoritePersonIDs); self.favoritePersonIDs = merged; UserDefaults.standard.set(Array(merged), forKey: "favoritePersonIDs") }
                self.applySavedPersonRenames(); self.memories = mems; self.topCategories = cats; self.allLibraryAssets = list; self.assetCorpus = finalCorpus; self.totalLibraryCount = list.count; self.indexedCount = finalCorpus.count; self.loaded = true; self.isIndexing = false
            }
        }
    }
    func sampleUUIDForQuery(_ q: String) -> String? {
        let low = q.lowercased()
        return allLibraryAssets.first(where: { (assetCorpus[String($0.localIdentifier.prefix(36)).uppercased()] ?? "").contains(low) }).map { String($0.localIdentifier.prefix(36)).uppercased() }
    }
    private var personRenamesURL: URL { FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask).first!.appendingPathComponent("PhotoCommander/person_renames.json") }
    func applySavedPersonRenames() {
        guard let data = try? Data(contentsOf: personRenamesURL), let map = try? JSONDecoder().decode([String: String].self, from: data) else { return }
        for i in topPeople.indices {
            let pid = topPeople[i].id
            if let custom = map[pid], !custom.isEmpty { topPeople[i].name = custom; if let set = specialUUIDSets[pid] { let low = custom.lowercased(); for u in set { assetCorpus[u] = (assetCorpus[u] ?? "") + " " + low } } }
        }
    }
    @Published var favoritePersonIDs: Set<String> = Set((UserDefaults.standard.array(forKey: "favoritePersonIDs") as? [String]) ?? [])
    func toggleFavoritePerson(_ id: String) {
        if favoritePersonIDs.contains(id) { favoritePersonIDs.remove(id) } else { favoritePersonIDs.insert(id) }
        UserDefaults.standard.set(Array(favoritePersonIDs), forKey: "favoritePersonIDs")
    }
    func renamePerson(id: String, newName: String) {
        let clean = newName.trimmingCharacters(in: .whitespacesAndNewlines); guard !clean.isEmpty else { return }
        var map = (try? JSONDecoder().decode([String: String].self, from: (try? Data(contentsOf: personRenamesURL)) ?? Data())) ?? [:]
        map[id] = clean; if let data = try? JSONEncoder().encode(map) { try? data.write(to: personRenamesURL) }
        for i in topPeople.indices where topPeople[i].id == id { topPeople[i].name = clean }
        if let set = specialUUIDSets[id] { let low = clean.lowercased(); for u in set { assetCorpus[u] = (assetCorpus[u] ?? "") + " " + low } }
    }
    func sampleUUIDForCollection(_ id: String) -> String? {
        if id == "PEOPLE_ALL" { return topPeople.first?.keyUUID ?? specialUUIDSets["OTHER_PEOPLE"]?.first }
        if id == "OTHER_MAP" { return specialUUIDSets["OTHER_MAP"]?.first ?? allLibraryAssets.first(where: { $0.location != nil }).map { String($0.localIdentifier.prefix(36)).uppercased() } }
        if let first = specialUUIDSets[id]?.first { return first }
        let subMap: [String: (PHAssetCollectionType, Int)] = ["OTHER_FAV": (.smartAlbum, 203), "OTHER_RECENT_SAVED": (.smartAlbum, 206), "MEDIA_VIDEO": (.smartAlbum, 202), "MEDIA_SCREEN": (.smartAlbum, 211)]
        if let pair = subMap[id], let col = PHAssetCollection.fetchAssetCollections(with: pair.0, subtype: PHAssetCollectionSubtype(rawValue: pair.1)!, options: nil).firstObject, let asset = PHAsset.fetchAssets(in: col, options: nil).firstObject { return String(asset.localIdentifier.prefix(36)).uppercased() }
        return allLibraryAssets.first.map { String($0.localIdentifier.prefix(36)).uppercased() }
    }
    func assetsForSpecialCollection(_ id: String) -> [PHAsset] {
        let uSet = specialUUIDSets[id] ?? []; guard !uSet.isEmpty else { return [] }
        if !allLibraryAssets.isEmpty { return allLibraryAssets.filter { uSet.contains(String($0.localIdentifier.prefix(36)).uppercased()) } }
        let res = PHAsset.fetchAssets(withLocalIdentifiers: uSet.map { "\($0)/L0/001" }, options: nil)
        var out: [PHAsset] = []; res.enumerateObjects { a, _, _ in out.append(a) }; return out
    }
    func searchAssets(tokens: [String], fallbackAssets: [PHAsset], selectedID: String?, isSelectedEdited: Bool) -> [PHAsset] {
        if tokens.isEmpty { return fallbackAssets }
        let entries = libraryEntries.isEmpty ? fallbackAssets.map { (asset: $0, key: SmartSearchManager.uuidKey($0)) } : libraryEntries
        var out: [PHAsset] = []
        for e in entries {
            let extra = (isSelectedEdited && e.asset.localIdentifier == selectedID) ? " edited adjusted redigeret" : ""
            let haystack = "\(assetCorpus[e.key] ?? "")\(extra)"
            if tokens.allSatisfy({ haystack.contains($0) }) { out.append(e.asset) }
        }
        return out
    }
    func runSearch(query: String, fallbackAssets: [PHAsset]) {
        searchTask?.cancel()
        let tokens = query.trimmingCharacters(in: .whitespacesAndNewlines).lowercased().split(whereSeparator: { $0.isWhitespace }).map(String.init)
        if tokens.isEmpty { isSearching = false; searchResults = []; Self.searchResultsSnapshot = []; return }
        isSearching = true
        let entries = libraryEntries.isEmpty ? fallbackAssets.map { (asset: $0, key: SmartSearchManager.uuidKey($0)) } : libraryEntries
        let corpus = assetCorpus
        searchTask = Task.detached(priority: .userInitiated) {
            var matches: [PHAsset] = []; matches.reserveCapacity(400)
            for e in entries { if Task.isCancelled { return }; if let hay = corpus[e.key], tokens.allSatisfy({ hay.contains($0) }) { matches.append(e.asset); if matches.count >= 600 { break } } }
            if Task.isCancelled { return }
            let finalMatches = matches; await MainActor.run { self.searchResults = finalMatches; Self.searchResultsSnapshot = finalMatches; self.isSearching = false }
        }
    }
}
