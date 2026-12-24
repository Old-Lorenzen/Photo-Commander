import SwiftUI
import Photos

struct PhotoVersion: Codable, Identifiable, Equatable {
    var id: UUID = UUID()
    var name: String
    var recipe: EditRecipe
}

extension LibraryStore {
    private func versionsKey(for assetID: String) -> String { "ApertureVersions_" + assetID }
    private func activeVerKey(for assetID: String) -> String { "ApertureActiveVersion_" + assetID }

    func loadVersions(for assetID: String, baseRecipe: EditRecipe? = nil) -> [PhotoVersion] {
        if let data = UserDefaults.standard.data(forKey: versionsKey(for: assetID)),
           let decoded = try? JSONDecoder().decode([PhotoVersion].self, from: data),
           !decoded.isEmpty {
            return decoded
        }
        let initial = PhotoVersion(name: "Version 1", recipe: baseRecipe ?? loadSidecar(for: assetID) ?? EditRecipe())
        saveVersions([initial], for: assetID)
        return [initial]
    }

    func saveVersions(_ list: [PhotoVersion], for assetID: String) {
        if let data = try? JSONEncoder().encode(list) {
            UserDefaults.standard.set(data, forKey: versionsKey(for: assetID))
        }
    }

    func activeVersionID(for assetID: String, versions: [PhotoVersion]) -> UUID {
        if let raw = UserDefaults.standard.string(forKey: activeVerKey(for: assetID)),
           let uid = UUID(uuidString: raw),
           versions.contains(where: { $0.id == uid }) {
            return uid
        }
        return versions.first?.id ?? UUID()
    }

    func syncVersionsForSelectedAsset(initialRecipe: EditRecipe? = nil) {
        guard let aid = selectedAsset?.localIdentifier else {
            currentVersions = []; currentVersionID = nil; return
        }
        var list = loadVersions(for: aid, baseRecipe: initialRecipe)
        let activeID = activeVersionID(for: aid, versions: list)
        if let idx = list.firstIndex(where: { $0.id == activeID }) {
            if let initRec = initialRecipe {
                list[idx].recipe = initRec
                saveVersions(list, for: aid)
            }
            currentVersions = list
            currentVersionID = activeID
            if recipe != list[idx].recipe {
                recipe = list[idx].recipe
            }
        }
    }

    func persistCurrentRecipeToActiveVersion() {
        guard let aid = selectedAsset?.localIdentifier, let activeID = currentVersionID else { return }
        var list = currentVersions.isEmpty ? loadVersions(for: aid, baseRecipe: recipe) : currentVersions
        if let idx = list.firstIndex(where: { $0.id == activeID }) {
            list[idx].recipe = recipe
            currentVersions = list
            saveVersions(list, for: aid)
        }
    }

    func switchToVersion(_ version: PhotoVersion) {
        guard let aid = selectedAsset?.localIdentifier else { return }
        persistCurrentRecipeToActiveVersion()
        UserDefaults.standard.set(version.id.uuidString, forKey: activeVerKey(for: aid))
        currentVersionID = version.id
        recipe = version.recipe
        saveSidecar(for: aid, overrideRecipe: version.recipe)
        renderPreview()
        statusText = "Switched to \(version.name)"
    }

    func duplicateCurrentVersion() {
        guard let asset = selectedAsset else { return }
        let aid = asset.localIdentifier
        persistCurrentRecipeToActiveVersion()
        var list = currentVersions.isEmpty ? loadVersions(for: aid, baseRecipe: recipe) : currentVersions
        let nextNum = list.count + 1
        let copy = PhotoVersion(name: "Version \(nextNum)", recipe: recipe)
        list.append(copy)
        saveVersions(list, for: aid)
        UserDefaults.standard.set(copy.id.uuidString, forKey: activeVerKey(for: aid))
        currentVersions = list
        currentVersionID = copy.id
        saveSidecar(for: aid, overrideRecipe: copy.recipe)
        statusText = "Created \(copy.name) (Duplicate)"
    }

    func createNewVersionFromMaster() {
        guard let asset = selectedAsset else { return }
        let aid = asset.localIdentifier
        persistCurrentRecipeToActiveVersion()
        var list = currentVersions.isEmpty ? loadVersions(for: aid, baseRecipe: recipe) : currentVersions
        let nextNum = list.count + 1
        var fresh = EditRecipe()
        fresh.keywords = recipe.keywords
        fresh.rating = recipe.rating
        let ver = PhotoVersion(name: "Version \(nextNum) (Master)", recipe: fresh)
        list.append(ver)
        saveVersions(list, for: aid)
        UserDefaults.standard.set(ver.id.uuidString, forKey: activeVerKey(for: aid))
        currentVersions = list
        currentVersionID = ver.id
        recipe = fresh
        saveSidecar(for: aid, overrideRecipe: fresh)
        renderPreview()
        statusText = "Created \(ver.name) from Master"
    }

    func renameVersion(_ versionID: UUID, to newName: String) {
        let trimmed = newName.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty, let aid = selectedAsset?.localIdentifier else { return }
        var list = currentVersions
        if let idx = list.firstIndex(where: { $0.id == versionID }) {
            list[idx].name = trimmed
            currentVersions = list
            saveVersions(list, for: aid)
            statusText = "Renamed version to '\(trimmed)'"
        }
    }

    func deleteVersion(_ versionID: UUID) {
        guard let aid = selectedAsset?.localIdentifier, currentVersions.count > 1 else { return }
        var list = currentVersions
        list.removeAll { $0.id == versionID }
        saveVersions(list, for: aid)
        currentVersions = list
        if currentVersionID == versionID, let fallback = list.first {
            switchToVersion(fallback)
        }
        statusText = "Deleted version"
    }
}
