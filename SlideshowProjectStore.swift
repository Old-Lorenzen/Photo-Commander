import Foundation
import SwiftUI

struct SavedSlideshowProject: Codable, Identifiable, Equatable {
    var id: String = "SLIDESHOW_" + UUID().uuidString
    var title: String
    var parentFolderID: String? = nil
    var assetIDs: [String]
    var themeRaw: String = PhotoCommanderSlideshowTheme.kenBurns.rawValue
    var transitionRaw: String = PhotoCommanderSlideTransition.dissolve.rawValue
    var slideDuration: Double = 4.0
    var kenBurnsEnabled: Bool = true
    var showCaptions: Bool = false
    var soundtrackRaw: String = BuiltInSoundtrack.pianoPad.rawValue
    var customAudioPath: String = ""
    var matchMusicEnabled: Bool = false
    var createdAt: Date = Date()
}

@MainActor
final class SlideshowProjectStore: ObservableObject {
    static let shared = SlideshowProjectStore()
    @Published var projects: [SavedSlideshowProject] = []

    private let fileURL: URL = {
        let dir = FileManager.default.homeDirectoryForCurrentUser
            .appendingPathComponent("Desktop/Photo Comandor", isDirectory: true)
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        return dir.appendingPathComponent("slideshows.json")
    }()

    private init() {
        load()
    }

    func load() {
        guard let data = try? Data(contentsOf: fileURL),
              let decoded = try? JSONDecoder().decode([SavedSlideshowProject].self, from: data) else { return }
        projects = decoded
    }

    func saveToDisk() {
        if let data = try? JSONEncoder().encode(projects) {
            try? data.write(to: fileURL, options: .atomic)
        }
    }

    func upsert(_ project: SavedSlideshowProject) {
        if let idx = projects.firstIndex(where: { $0.id == project.id }) {
            projects[idx] = project
        } else {
            projects.insert(project, at: 0)
        }
        saveToDisk()
    }

    func rename(id: String, newTitle: String) {
        let clean = newTitle.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !clean.isEmpty, let idx = projects.firstIndex(where: { $0.id == id }) else { return }
        projects[idx].title = clean
        saveToDisk()
    }

    func addAssets(withIDs ids: [String], toSlideshowID id: String) -> Int {
        guard let idx = projects.firstIndex(where: { $0.id == id }) else { return 0 }
        var existing = Set(projects[idx].assetIDs)
        var added = 0
        for aid in ids where !aid.isEmpty && existing.insert(aid).inserted {
            projects[idx].assetIDs.append(aid)
            added += 1
        }
        if added > 0 { saveToDisk() }
        return added
    }

    func removeAssets(withIDs ids: [String], fromSlideshowID id: String) {
        guard let idx = projects.firstIndex(where: { $0.id == id }) else { return }
        let drop = Set(ids)
        projects[idx].assetIDs.removeAll { drop.contains($0) }
        saveToDisk()
    }

    func moveToFolder(id: String, folderID: String?) {
        guard let idx = projects.firstIndex(where: { $0.id == id }) else { return }
        projects[idx].parentFolderID = folderID
        saveToDisk()
    }

    func delete(id: String) {
        projects.removeAll { $0.id == id }
        saveToDisk()
    }
}
