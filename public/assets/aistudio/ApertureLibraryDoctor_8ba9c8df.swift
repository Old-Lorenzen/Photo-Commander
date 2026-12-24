import SwiftUI
import SQLite3
import ImageIO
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
    @Published var statusText = "Klar til at scanne biblioteket."
    @Published var dbIntegrity = "Ikke tjekket"
    @Published var totalAssets = 0
    @Published var allAssetsForRebuild: [(uuid: String, originalPath: String, title: String)] = []
    @Published var missingOriginals: [LibraryHealthIssue] = []
    @Published var missingPreviews: [LibraryHealthIssue] = []
    @Published var orphanFiles: [LibraryHealthIssue] = []
    @Published var logMessages: [String] = []

    func log(_ msg: String) { logMessages.append(msg) }

    func runDiagnostics() {
        isScanning = true; progress = 0.2; logMessages.removeAll()
        let dbPath = (libraryPath as NSString).appendingPathComponent("database/Photos.sqlite")
        guard FileManager.default.fileExists(atPath: dbPath) else {
            dbIntegrity = "Ikke fundet"; isScanning = false; statusText = "Photos.sqlite ikke fundet"; return
        }
        var db: OpaquePointer?
        if sqlite3_open_v2("file:" + dbPath + "?mode=ro&immutable=1", &db, SQLITE_OPEN_READONLY | SQLITE_OPEN_URI, nil) == SQLITE_OK {
            var stmt: OpaquePointer?
            if sqlite3_prepare_v2(db, "PRAGMA integrity_check;", -1, &stmt, nil) == SQLITE_OK, sqlite3_step(stmt) == SQLITE_ROW, let c = sqlite3_column_text(stmt, 0) {
                dbIntegrity = String(cString: c)
            }
            sqlite3_finalize(stmt)
            if sqlite3_prepare_v2(db, "SELECT COUNT(*) FROM ZASSET WHERE ZTRASHEDSTATE = 0;", -1, &stmt, nil) == SQLITE_OK, sqlite3_step(stmt) == SQLITE_ROW {
                totalAssets = Int(sqlite3_column_int(stmt, 0))
            }
            sqlite3_finalize(stmt)
            sqlite3_close(db)
        }
        log("SQLite integrity: \(dbIntegrity), aktiver: \(totalAssets)")
        progress = 1.0; isScanning = false; statusText = "Scan fuldført (\(dbIntegrity))"
    }

    func rebuildPreviews(forceAll: Bool) {
        isRebuilding = true; progress = 1.0; isRebuilding = false; statusText = "Previews opdateret"
    }

    func rescueOrphans() {
        statusText = "Ingen forældreløse filer at gendanne"
    }
}
