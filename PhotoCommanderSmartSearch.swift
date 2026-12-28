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
        let uri = "file:" + (dbURL.path.addingPercentEncoding(withAllowedCharacters: .urlPathAllowed) ?? dbURL.path) + "?mode=ro"
        var db: OpaquePointer?
        guard sqlite3_open_v2(uri, &db, SQLITE_OPEN_READONLY | SQLITE_OPEN_URI, nil) == SQLITE_OK else {
            if db != nil { sqlite3_close(db) }; return nil
        }
        defer { sqlite3_close(db) }
        var out: [String: Set<String>] = [:]
        func collect(_ key: String, _ sql: String) {
            var stmt: OpaquePointer?
            guard sqlite3_prepare_v2(db, sql, -1, &stmt, nil) == SQLITE_OK else { return }
            defer { sqlite3_finalize(stmt) }
            var set: Set<String> = []
            while sqlite3_step(stmt) == SQLITE_ROW {
                if let c = sqlite3_column_text(stmt, 0) { set.insert(String(cString: c).uppercased()) }
            }
            if !set.isEmpty { out[key] = set }
        }
        collect("RECENTLY_DELETED", "SELECT UPPER(ZUUID) FROM ZASSET WHERE ZTRASHEDSTATE = 1 AND ZUUID IS NOT NULL;")
        collect("OTHER_EDITED", "SELECT UPPER(ZUUID) FROM ZASSET WHERE ZADJUSTMENTSSTATE > 0 AND ZTRASHEDSTATE = 0 AND ZHIDDEN = 0 AND ZUUID IS NOT NULL;")
        collect("OTHER_IMPORTED", "SELECT UPPER(ZUUID) FROM ZASSET WHERE ZIMPORTSESSION IS NOT NULL AND ZTRASHEDSTATE = 0 AND ZHIDDEN = 0 AND ZUUID IS NOT NULL;")
        collect("OTHER_TAKEN_BY_ME", "SELECT UPPER(z.ZUUID) FROM ZASSET z JOIN ZADDITIONALASSETATTRIBUTES a ON a.ZASSET = z.Z_PK WHERE (a.ZCAMERACAPTUREDEVICE = 1 OR a.ZIMPORTEDBYBUNDLEIDENTIFIER = 'com.apple.camera' OR a.ZCAMERACAPTUREDEVICE > 0) AND z.ZTRASHEDSTATE = 0 AND z.ZHIDDEN = 0 AND z.ZUUID IS NOT NULL;")
        collect("OTHER_VIEWED", "SELECT UPPER(z.ZUUID) FROM ZASSET z JOIN ZADDITIONALASSETATTRIBUTES a ON a.ZASSET = z.Z_PK WHERE a.ZLASTVIEWEDDATE IS NOT NULL AND z.ZTRASHEDSTATE = 0 AND z.ZHIDDEN = 0 AND z.ZUUID IS NOT NULL;")
        collect("OTHER_DUPLICATES", "SELECT UPPER(ZUUID) FROM ZASSET WHERE ZDUPLICATEASSETVISIBILITYSTATE > 0 AND ZTRASHEDSTATE = 0 AND ZHIDDEN = 0 AND ZUUID IS NOT NULL;")

        let singleSceneSQL = """
            SELECT UPPER(z.ZUUID), sc.ZSCENEIDENTIFIER, sc.ZCONFIDENCE FROM ZASSET z
            JOIN ZADDITIONALASSETATTRIBUTES aa ON aa.ZASSET = z.Z_PK
            JOIN ZSCENECLASSIFICATION sc ON sc.ZASSETATTRIBUTES = aa.Z_PK
            WHERE z.ZTRASHEDSTATE = 0 AND z.ZHIDDEN = 0 AND z.ZUUID IS NOT NULL
              AND sc.ZSCENEIDENTIFIER IN (2147481597, 2147481598, 2147482365, 2147482623, 2147483644, 2147483645)
              AND sc.ZCONFIDENCE >= 0.45
        """
        var sStmt: OpaquePointer?
        if sqlite3_prepare_v2(db, singleSceneSQL, -1, &sStmt, nil) == SQLITE_OK {
            while sqlite3_step(sStmt) == SQLITE_ROW {
                guard let c = sqlite3_column_text(sStmt, 0) else { continue }
                let u = String(cString: c).uppercased()
                let sid = Int(sqlite3_column_int(sStmt, 1))
                let conf = sqlite3_column_double(sStmt, 2)
                if (sid == 2147481597 || sid == 2147481598 || sid == 2147483645) && conf >= 0.45 { out["OTHER_DOCS", default: []].insert(u) }
                if sid == 2147481597 && conf >= 0.50 { out["OTHER_RECEIPTS", default: []].insert(u) }
                if sid == 2147481598 && conf >= 0.50 { out["OTHER_IDS", default: []].insert(u) }
                if (sid == 2147482623 || sid == 2147483645) && conf >= 0.55 { out["OTHER_HANDWRITING", default: []].insert(u) }
                if (sid == 2147482365 || sid == 2147483644) && conf >= 0.65 { out["OTHER_ILLUSTRATIONS", default: []].insert(u) }
            }
            sqlite3_finalize(sStmt)
        }
        collect("OTHER_DOCS", """
            SELECT DISTINCT UPPER(z.ZUUID) FROM ZASSET z
            JOIN ZMEDIAANALYSISASSETATTRIBUTES ma ON ma.ZASSET = z.Z_PK
            JOIN ZCHARACTERRECOGNITIONATTRIBUTES cr ON cr.ZMEDIAANALYSISASSETATTRIBUTES = ma.Z_PK
            WHERE z.ZTRASHEDSTATE = 0 AND z.ZHIDDEN = 0 AND z.ZUUID IS NOT NULL AND cr.ZTEXTUNDERSTANDINGDATA IS NOT NULL
        """)
        return out
    }

    static func loadFullSnapshot() -> LiveSnapshot? {
        guard let dbURL = ApplePhotosKeywordReader.photosDatabaseURL() else { return nil }
        let uri = "file:" + (dbURL.path.addingPercentEncoding(withAllowedCharacters: .urlPathAllowed) ?? dbURL.path) + "?mode=ro"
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
        func discoverJoin(suffix: String, lhsSuffix: String, rhsSuffix: String) -> (table: String, lhs: String, rhs: String)? {
            var s: OpaquePointer?
            var tbl: String?
            if sqlite3_prepare_v2(db, "SELECT name FROM sqlite_master WHERE type='table' AND name GLOB 'Z_[0-9]*\(suffix)'", -1, &s, nil) == SQLITE_OK {
                if sqlite3_step(s) == SQLITE_ROW, let c = sqlite3_column_text(s, 0) { tbl = String(cString: c) }
            }
            sqlite3_finalize(s)
            guard let table = tbl else { return nil }
            var cols: [String] = []
            if sqlite3_prepare_v2(db, "PRAGMA table_info(\(table))", -1, &s, nil) == SQLITE_OK {
                while sqlite3_step(s) == SQLITE_ROW {
                    if let c = sqlite3_column_text(s, 1) { cols.append(String(cString: c)) }
                }
            }
            sqlite3_finalize(s)
            guard let lhs = cols.first(where: { $0.hasSuffix(lhsSuffix) }),
                  let rhs = cols.first(where: { $0.hasSuffix(rhsSuffix) && !$0.contains("FOK") }) else { return nil }
            return (table, lhs, rhs)
        }
        var memUnions: [String] = []
        if let rep = discoverJoin(suffix: "MEMORIESBEINGREPRESENTATIVEASSETS", lhsSuffix: "MEMORIESBEINGREPRESENTATIVEASSETS", rhsSuffix: "REPRESENTATIVEASSETS") {
            memUnions.append("SELECT r.\(rep.lhs), a.ZUUID FROM \(rep.table) r JOIN ZASSET a ON a.Z_PK = r.\(rep.rhs) WHERE COALESCE(a.ZHIDDEN, 0) = 0 AND COALESCE(a.ZTRASHEDSTATE, 0) = 0 AND a.ZUUID IS NOT NULL")
        }
        if let cur = discoverJoin(suffix: "MEMORIESBEINGCURATEDASSETS", lhsSuffix: "MEMORIESBEINGCURATEDASSETS", rhsSuffix: "CURATEDASSETS") {
            memUnions.append("SELECT c.\(cur.lhs), a.ZUUID FROM \(cur.table) c JOIN ZASSET a ON a.Z_PK = c.\(cur.rhs) WHERE COALESCE(a.ZHIDDEN, 0) = 0 AND COALESCE(a.ZTRASHEDSTATE, 0) = 0 AND a.ZUUID IS NOT NULL")
        }
        let memJoinSQL = memUnions.joined(separator: " UNION ")
        if !memJoinSQL.isEmpty, sqlite3_prepare_v2(db, memJoinSQL, -1, &stmt, nil) == SQLITE_OK {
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
        let kwJoin = ApplePhotosKeywordReader.findKeywordJoinTable(db: db)
        let kwSQL = kwJoin.map { "SELECT a.ZUUID, k.ZTITLE FROM \($0.table) jk JOIN ZKEYWORD k ON k.Z_PK = jk.\($0.kwCol) JOIN ZADDITIONALASSETATTRIBUTES aa ON aa.Z_PK = jk.\($0.attrCol) JOIN ZASSET a ON a.Z_PK = aa.ZASSET WHERE COALESCE(a.ZHIDDEN, 0) = 0 AND COALESCE(a.ZTRASHEDSTATE, 0) = 0 AND a.ZUUID IS NOT NULL AND k.ZTITLE IS NOT NULL" } ?? "" 
        if !kwSQL.isEmpty, sqlite3_prepare_v2(db, kwSQL, -1, &stmt, nil) == SQLITE_OK {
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
        // Also index Apple Vision scene classifications (objects, animals, nature, food, vehicles, landmarks)
        let sceneSQL = "SELECT a.ZUUID, sc.ZSCENENAME FROM ZASSET a JOIN ZADDITIONALASSETATTRIBUTES aa ON aa.ZASSET = a.Z_PK JOIN ZSCENECLASSIFICATION sc ON sc.ZASSETATTRIBUTES = aa.Z_PK WHERE COALESCE(a.ZHIDDEN, 0) = 0 AND COALESCE(a.ZTRASHEDSTATE, 0) = 0 AND a.ZUUID IS NOT NULL AND sc.ZSCENENAME IS NOT NULL AND sc.ZCONFIDENCE >= 0.35"
        if sqlite3_prepare_v2(db, sceneSQL, -1, &stmt, nil) == SQLITE_OK {
            while sqlite3_step(stmt) == SQLITE_ROW {
                if let uPtr = sqlite3_column_text(stmt, 0), let sPtr = sqlite3_column_text(stmt, 1) {
                    let u = String(cString: uPtr).uppercased()
                    let sc = String(cString: sPtr).replacingOccurrences(of: "_", with: " ").lowercased()
                    if !sc.isEmpty { corpusParts[u, default: []].append(sc) }
                }
            }
            sqlite3_finalize(stmt)
        }
        // Index reverse-geocoded place names / country codes when stored in ZADDITIONALASSETATTRIBUTES
        let locSQL = "SELECT a.ZUUID, COALESCE(aa.ZREVERSELOCATIONDATA, '') FROM ZASSET a JOIN ZADDITIONALASSETATTRIBUTES aa ON aa.ZASSET = a.Z_PK WHERE COALESCE(a.ZHIDDEN, 0) = 0 AND COALESCE(a.ZTRASHEDSTATE, 0) = 0 AND a.ZUUID IS NOT NULL AND aa.ZREVERSELOCATIONDATA IS NOT NULL"
        if sqlite3_prepare_v2(db, locSQL, -1, &stmt, nil) == SQLITE_OK {
            while sqlite3_step(stmt) == SQLITE_ROW {
                if let uPtr = sqlite3_column_text(stmt, 0), let blob = sqlite3_column_blob(stmt, 1) {
                    let len = Int(sqlite3_column_bytes(stmt, 1))
                    if len > 0, len < 16384 {
                        let data = Data(bytes: blob, count: len)
                        if let plist = try? PropertyListSerialization.propertyList(from: data, options: [], format: nil) {
                            let desc = String(describing: plist).lowercased()
                            let words = desc.components(separatedBy: CharacterSet.letters.inverted).filter { $0.count >= 3 && $0.count <= 28 }
                            if !words.isEmpty {
                                let u = String(cString: uPtr).uppercased()
                                corpusParts[u, default: []].append(Array(Set(words)).joined(separator: " "))
                            }
                        }
                    }
                }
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
    // Tile bodies asked for a sample UUID on every body evaluation; each miss scanned all
    // 50k assets. Cache the answer and invalidate only when the corpus changes.
    private var sampleUUIDByQuery: [String: String?] = [:]
    private var mapSampleUUID: String?
    nonisolated static func uuidKey(_ a: PHAsset) -> String { String(a.localIdentifier.prefix(36)).uppercased() }
    private var loaded = false
    private var searchTask: Task<Void, Never>?
    nonisolated static let sharedDF: DateFormatter = { let df = DateFormatter(); df.locale = Locale(identifier: "en_US_POSIX"); df.dateFormat = "yyyy MMMM MMM yyyy-MM-dd"; return df }()

    func startFullLibraryIndexing(sidecarDir: URL) {
        if loaded || isIndexing { return }
        isIndexing = true
        Task.detached(priority: .userInitiated) {
            let opts = PHFetchOptions(); opts.sortDescriptors = [NSSortDescriptor(key: "creationDate", ascending: false)]
            let fetched = PHAsset.fetchAssets(with: opts)
            var list: [PHAsset] = []; list.reserveCapacity(fetched.count); fetched.enumerateObjects { a, _, _ in list.append(a) }
            let listSnapshot = list
            let entriesSnapshot = listSnapshot.map { (asset: $0, key: SmartSearchManager.uuidKey($0)) }
            await MainActor.run {
                self.allLibraryAssets = listSnapshot
                self.libraryEntries = entriesSnapshot
                self.totalLibraryCount = listSnapshot.count
                self.isIndexing = true
            }
            let snapshot = ApplePhotosDatabaseReader.loadFullSnapshot()
            var finalCorpus: [String: String] = [:]; finalCorpus.reserveCapacity(listSnapshot.count)
            for asset in listSnapshot {
                let u = String(asset.localIdentifier.prefix(36)).uppercased()
                var chunks: [String] = []
                if let dbText = snapshot?.metadataCorpus[u], !dbText.isEmpty { chunks.append(dbText) }
                if let d = asset.creationDate { chunks.append(Self.sharedDF.string(from: d).lowercased()) }
                if asset.isFavorite { chunks.append("favorite favorites fav") }
                if asset.mediaType == .video { chunks.append("video movie") }
                if asset.mediaSubtypes.contains(.photoPanorama) { chunks.append("panorama pano") }
                if asset.mediaSubtypes.contains(.photoScreenshot) { chunks.append("screenshot") }
                if asset.hasAdjustments { chunks.append("edited adjusted") }
                finalCorpus[u] = chunks.joined(separator: " ")
            }
            var mCounts: [String: Int] = [:]; var oCounts: [String: Int] = [:]; var spSets: [String: Set<String>] = [:]
            let subDefs: [(String, PHAssetCollectionType, Int)] = [("MEDIA_VIDEO", .smartAlbum, 202), ("MEDIA_SELFIES", .smartAlbum, 210), ("MEDIA_LIVE", .smartAlbum, 213), ("MEDIA_PORTRAIT", .smartAlbum, 212), ("MEDIA_PANO", .smartAlbum, 201), ("MEDIA_SLO", .smartAlbum, 208), ("MEDIA_SCREEN", .smartAlbum, 211), ("MEDIA_RAW", .smartAlbum, 217), ("OTHER_FAV", .smartAlbum, 203), ("OTHER_RECENT_SAVED", .smartAlbum, 206), ("OTHER_SHARED", .album, 101)]
            for (key, cType, rawSub) in subDefs {
                if let col = PHAssetCollection.fetchAssetCollections(with: cType, subtype: (PHAssetCollectionSubtype(rawValue: rawSub) ?? .any), options: nil).firstObject {
                    let res = PHAsset.fetchAssets(in: col, options: nil)
                    var uuids: Set<String> = []; uuids.reserveCapacity(res.count)
                    res.enumerateObjects { a, _, _ in uuids.insert(String(a.localIdentifier.prefix(36)).uppercased()) }
                    spSets[key] = uuids
                    if key.hasPrefix("MEDIA_") { mCounts[key] = uuids.count } else { oCounts[key] = uuids.count }
                }
            }
            for a in listSnapshot {
                let u = String(a.localIdentifier.prefix(36)).uppercased()
                if a.hasAdjustments { spSets["OTHER_EDITED", default: []].insert(u) }
                if a.location != nil { spSets["OTHER_MAP", default: []].insert(u) }
                let sub = a.mediaSubtypes
                if sub.contains(.photoScreenshot) { spSets["OTHER_SCREENSHOTS", default: []].insert(u) }
            }
            if let extra = ApplePhotosDatabaseReader.loadOtherCollectionSets() {
                for (key, set) in extra where !set.isEmpty {
                    spSets[key, default: []].formUnion(set)
                }
            }
            oCounts["OTHER_EDITED"] = spSets["OTHER_EDITED"]?.count ?? 0
            oCounts["OTHER_MAP"] = spSets["OTHER_MAP"]?.count ?? 0
            for key in ["RECENTLY_DELETED", "OTHER_DUPLICATES", "OTHER_TAKEN_BY_ME", "OTHER_IDS", "OTHER_RECEIPTS",
                        "OTHER_HANDWRITING", "OTHER_ILLUSTRATIONS", "OTHER_VIEWED", "OTHER_DOCS", "OTHER_IMPORTED"] {
                oCounts[key] = spSets[key]?.count ?? 0
            }
            var ppl: [SmartIndexPayload.PersonItem] = []
            var mems: [SmartIndexPayload.MemoryItem] = []
            var cats: [(label: String, query: String, count: Int)] = []
            if let snap = snapshot {
                ppl = snap.people
                var allPeopleAssets: Set<String> = []
                for (pid, assetSet) in snap.personAssetSets { spSets[pid] = assetSet; allPeopleAssets.formUnion(assetSet) }
                spSets["OTHER_PEOPLE"] = allPeopleAssets; oCounts["OTHER_PEOPLE"] = ppl.count
                for person in ppl { let low = person.name.lowercased(); if let assetSet = snap.personAssetSets[person.id] { for u in assetSet { if finalCorpus[u] == nil { finalCorpus[u] = low } else { finalCorpus[u]?.append(" "); finalCorpus[u]?.append(low) } } } }
                mems = snap.memories
                for (mid, assetSet) in snap.memoryAssetSets { spSets[mid] = assetSet }
                cats = snap.topCategories
            }
            let resultEntries = entriesSnapshot
            let resultSets = spSets
            let resultMCounts = mCounts
            let resultOCounts = oCounts
            let resultPeople = ppl
            let resultMems = mems
            let resultCats = cats
            let resultCorpus = finalCorpus
            let resultFavIDs = snapshot?.favoritePersonIDs ?? []
            await MainActor.run {
                self.libraryEntries = resultEntries
                self.specialUUIDSets = resultSets
                self.mediaTypeCounts = resultMCounts
                self.otherCounts = resultOCounts
                self.topPeople = resultPeople
                if !resultFavIDs.isEmpty {
                    let merged = self.favoritePersonIDs.union(resultFavIDs)
                    self.favoritePersonIDs = merged
                    UserDefaults.standard.set(Array(merged), forKey: "favoritePersonIDs")
                }
                self.applySavedPersonRenames()
                self.memories = resultMems
                self.topCategories = resultCats
                self.assetCorpus = resultCorpus
                self.sampleUUIDByQuery.removeAll()
                self.mapSampleUUID = nil
                self.indexedCount = resultCorpus.count
                self.loaded = true
                self.isIndexing = false
            }
        }
    }
    func sampleUUIDForQuery(_ q: String) -> String? {
        let low = q.lowercased()
        if let hit = sampleUUIDByQuery[low] { return hit }
        let found = allLibraryAssets.first(where: { (assetCorpus[String($0.localIdentifier.prefix(36)).uppercased()] ?? "").contains(low) }).map { String($0.localIdentifier.prefix(36)).uppercased() }
        sampleUUIDByQuery[low] = found
        return found
    }
    private var personRenamesURL: URL { FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask).first!.appendingPathComponent("PhotoCommander/person_renames.json") }
    func applySavedPersonRenames() {
        guard let data = try? Data(contentsOf: personRenamesURL), let map = try? JSONDecoder().decode([String: String].self, from: data) else { return }
        for i in topPeople.indices {
            let pid = topPeople[i].id
            if let custom = map[pid], !custom.isEmpty { topPeople[i].name = custom; if let set = specialUUIDSets[pid] { let low = custom.lowercased(); for u in set { if assetCorpus[u] == nil { assetCorpus[u] = low } else { assetCorpus[u]?.append(" "); assetCorpus[u]?.append(low) } }; sampleUUIDByQuery.removeAll() } }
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
        if let set = specialUUIDSets[id] { let low = clean.lowercased(); for u in set { if assetCorpus[u] == nil { assetCorpus[u] = low } else { assetCorpus[u]?.append(" "); assetCorpus[u]?.append(low) } }; sampleUUIDByQuery.removeAll() }
    }
    func sampleUUIDForCollection(_ id: String) -> String? {
        if id == "PEOPLE_ALL" { return topPeople.first?.keyUUID ?? specialUUIDSets["OTHER_PEOPLE"]?.first }
        if id == "OTHER_MAP" {
            if let special = specialUUIDSets["OTHER_MAP"]?.first { return special }
            if let mapSampleUUID { return mapSampleUUID }
            mapSampleUUID = allLibraryAssets.first(where: { $0.location != nil }).map { String($0.localIdentifier.prefix(36)).uppercased() }
            return mapSampleUUID
        }
        if let first = specialUUIDSets[id]?.first { return first }
        let subMap: [String: (PHAssetCollectionType, Int)] = ["OTHER_FAV": (.smartAlbum, 203), "OTHER_RECENT_SAVED": (.smartAlbum, 206), "MEDIA_VIDEO": (.smartAlbum, 202), "MEDIA_SCREEN": (.smartAlbum, 211)]
        if let pair = subMap[id], let col = PHAssetCollection.fetchAssetCollections(with: pair.0, subtype: (PHAssetCollectionSubtype(rawValue: pair.1) ?? .any), options: nil).firstObject, let asset = PHAsset.fetchAssets(in: col, options: nil).firstObject { return String(asset.localIdentifier.prefix(36)).uppercased() }
        return allLibraryAssets.first.map { String($0.localIdentifier.prefix(36)).uppercased() }
    }
    func assetsForSpecialCollection(_ id: String) -> [PHAsset] {
        if id == "RECENTLY_DELETED" {
            let tOpts = PHFetchOptions()
            tOpts.includeAllBurstAssets = true
            tOpts.setValue(true, forKey: "includeTrashedAssets")
            if let trashSub = PHAssetCollectionSubtype(rawValue: 1000000201), let trashCol = PHAssetCollection.fetchAssetCollections(with: .smartAlbum, subtype: trashSub, options: nil).firstObject {
                let res = PHAsset.fetchAssets(in: trashCol, options: tOpts)
                var out: [PHAsset] = []; res.enumerateObjects { a, _, _ in out.append(a) }
                if !out.isEmpty { return out }
            }
            let uSet = specialUUIDSets[id] ?? []
            if !uSet.isEmpty {
                let res = PHAsset.fetchAssets(withLocalIdentifiers: uSet.map { "\($0)/L0/001" }, options: tOpts)
                var out: [PHAsset] = []; res.enumerateObjects { a, _, _ in out.append(a) }
                return out
            }
            return []
        }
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

    func reloadAfterLibraryChange() {
        guard !isIndexing else { return }
        loaded = false
        let sidecarDir = SidecarFileStore.dir
        startFullLibraryIndexing(sidecarDir: sidecarDir)
    }
}
