import SwiftUI
import Combine

struct UserDarktablePreset: Codable, Identifiable, Equatable {
    var id: UUID = UUID()
    var name: String
    var createdAt: Date = Date()
    var recipe: EditRecipe
}

@MainActor
final class UserPresetsStore: ObservableObject {
    static let shared = UserPresetsStore()
    @Published private(set) var presets: [UserDarktablePreset] = []

    private var fileURL: URL {
        let base = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask).first
            ?? FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent("Library/Application Support")
        let dir = base.appendingPathComponent("PhotoCommander", isDirectory: true)
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        return dir.appendingPathComponent("UserDarktablePresets.json")
    }

    private init() {
        if let data = try? Data(contentsOf: fileURL),
           let decoded = try? JSONDecoder().decode([UserDarktablePreset].self, from: data) {
            presets = decoded
        }
    }

    func saveCurrentRecipe(name: String, from store: LibraryStore) {
        let clean = name.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !clean.isEmpty else { return }
        var snap = store.recipe
        snap.spots = []
        if let idx = presets.firstIndex(where: { $0.name.caseInsensitiveCompare(clean) == .orderedSame }) {
            presets[idx].recipe = snap
            presets[idx].createdAt = Date()
        } else {
            presets.insert(UserDarktablePreset(name: clean, recipe: snap), at: 0)
        }
        persist()
        store.statusText = "Saved preset '\(clean)' ✓"
    }

    func applyPreset(_ preset: UserDarktablePreset, to store: LibraryStore, dt: DarktableEmbeddedEngine) {
        var applied = preset.recipe
        applied.keywords = store.recipe.keywords
        applied.rating = store.recipe.rating
        applied.isRejected = store.recipe.isRejected
        applied.spots = store.recipe.spots
        applied.strokes = store.recipe.strokes
        applied.cropX = store.recipe.cropX
        applied.cropY = store.recipe.cropY
        applied.cropW = store.recipe.cropW
        applied.cropH = store.recipe.cropH
        applied.cropZoom = store.recipe.cropZoom
        applied.straightenAngle = store.recipe.straightenAngle
        applied.flipH = store.recipe.flipH
        applied.gc.geometry = store.recipe.gc.geometry
        applied.gc.retouch = store.recipe.gc.retouch
        store.recipe = applied
        dt.loadFromRecipe(applied)
        store.renderPreview(isInteractive: false)
        store.statusText = "Applied preset '\(preset.name)' ✓"
    }

    func deletePreset(id: UUID) {
        presets.removeAll { $0.id == id }
        persist()
    }

    private func persist() {
        if let data = try? JSONEncoder().encode(presets) {
            try? data.write(to: fileURL, options: .atomic)
        }
    }
}
