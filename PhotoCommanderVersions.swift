import SwiftUI
import Photos

struct PhotoVersion: Codable, Identifiable, Equatable {
    var id: UUID = UUID()
    var name: String
    var recipe: EditRecipe
    /// Path of the AI-denoised RAW this version points at, when it is a denoise version.
    /// Optional so versions saved before this field still decode.
    var aiDenoisePath: String? = nil
    var aiDenoiseModel: String? = nil

    var isAIDenoised: Bool {
        if let p = aiDenoisePath, !p.isEmpty { return true }
        return name.localizedCaseInsensitiveContains("AI Denoise")
    }
}

/// Shared check used by Smart Albums to find photos that had AI Denoise applied.
/// The app records AI denoise in `recipe.gc.noise.learned`, in `rawForgeOverridesMap`,
/// and in named AI Denoise versions — not in `aiDenoiseStrength`, which stays 0.
enum AIDenoiseDetector {
    static func isAIDenoised(assetID: String, sidecar: EditRecipe? = nil) -> Bool {
        let rec = sidecar ?? SidecarFileStore.load(assetID)
        if let rec {
            let n = rec.gc.noise
            if n.enabled && (n.learned == "fast" || n.learned == "balanced" || n.learned == "best") { return true }
            if rec.aiDenoiseStrength > 0.005 { return true }
        }
        if let map = UserDefaults.standard.dictionary(forKey: "rawForgeOverridesMap") as? [String: String],
           let path = map[assetID], FileManager.default.fileExists(atPath: path) { return true }
        if let data = UserDefaults.standard.data(forKey: "ApertureVersions_" + assetID),
           let versions = try? JSONDecoder().decode([PhotoVersion].self, from: data),
           versions.contains(where: { $0.isAIDenoised }) { return true }
        return false
    }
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
        let override = rawForgeOverrides[assetID]
        let initial = PhotoVersion(
            name: override != nil ? "AI Denoise" : "Original (RAW)",
            recipe: baseRecipe ?? loadSidecar(for: assetID) ?? EditRecipe(),
            aiDenoisePath: override?.path
        )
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
            applyVersionDenoiseOverride(list[idx], for: aid, triggerRender: false)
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
        applyVersionDenoiseOverride(version, for: aid, triggerRender: false)
        recipe = version.recipe
        saveSidecar(for: aid, overrideRecipe: version.recipe)
        renderPreview()
        statusText = "Switched to \(version.name)"
    }

    /// Points `rawForgeOverrides` at the AI-denoised RAW this version owns, or removes it for a
    /// plain version. Without this, switching versions left the previous denoise baked in.
    func applyVersionDenoiseOverride(_ version: PhotoVersion, for assetID: String, triggerRender: Bool = true) {
        let prev = rawForgeOverrides[assetID]?.path
        if let path = version.aiDenoisePath, !path.isEmpty, FileManager.default.fileExists(atPath: path) {
            if prev != path {
                rawForgeOverrides[assetID] = URL(fileURLWithPath: path)
                lastRawKey = ""
                if triggerRender { renderPreview() }
            }
        } else if prev != nil {
            rawForgeOverrides.removeValue(forKey: assetID)
            lastRawKey = ""
            if triggerRender { renderPreview() }
        }
    }

    /// Records a finished AI denoise as a version of its own, so Original stays reachable.
    func registerAIDenoiseVersion(for assetID: String, outputURL: URL, modelTag: String) {
        let isCurrent = selectedAsset?.localIdentifier == assetID
        var list = (isCurrent && !currentVersions.isEmpty) ? currentVersions : loadVersions(for: assetID)
        if let first = list.indices.first, list[first].aiDenoisePath == nil, list[first].name == "Version 1" {
            list[first].name = "Original (RAW)"
        }
        let title = "AI Denoise · \(modelTag)"
        // Only replace the denoise link on the *active* version. Replacing the first denoised
        // version in the list clobbered a different version whenever the user had switched.
        let activeUUID = isCurrent
            ? currentVersionID
            : UUID(uuidString: UserDefaults.standard.string(forKey: activeVerKey(for: assetID)) ?? "")
        let activeIdx = activeUUID.flatMap { id in list.firstIndex(where: { $0.id == id }) }
        if let idx = activeIdx, list[idx].aiDenoisePath != nil {
            list[idx].name = title
            list[idx].aiDenoisePath = outputURL.path
            list[idx].aiDenoiseModel = modelTag
            saveVersions(list, for: assetID)
            if isCurrent {
                currentVersions = list
                currentVersionID = list[idx].id
                UserDefaults.standard.set(list[idx].id.uuidString, forKey: activeVerKey(for: assetID))
            }
        } else {
            let baseRecipe = isCurrent ? recipe : (activeIdx.flatMap { list[$0].recipe } ?? list.last?.recipe ?? EditRecipe())
            let newVersion = PhotoVersion(name: title, recipe: baseRecipe, aiDenoisePath: outputURL.path, aiDenoiseModel: modelTag)
            list.append(newVersion)
            saveVersions(list, for: assetID)
            if isCurrent {
                currentVersions = list
                currentVersionID = newVersion.id
                UserDefaults.standard.set(newVersion.id.uuidString, forKey: activeVerKey(for: assetID))
            }
        }
    }

    /// Drops the denoise link from the active version (used by Reset to Original).
    func clearAIDenoiseOnActiveVersion(for assetID: String) {
        var list = (selectedAsset?.localIdentifier == assetID && !currentVersions.isEmpty) ? currentVersions : loadVersions(for: assetID)
        let target = (selectedAsset?.localIdentifier == assetID ? currentVersionID : nil) ?? list.first?.id
        guard let idx = list.firstIndex(where: { $0.id == target }) else { return }
        list[idx].aiDenoisePath = nil
        list[idx].aiDenoiseModel = nil
        if list[idx].name.localizedCaseInsensitiveContains("AI Denoise") { list[idx].name = "Original (RAW)" }
        saveVersions(list, for: assetID)
        if selectedAsset?.localIdentifier == assetID { currentVersions = list }
    }

    func duplicateCurrentVersion() {
        guard let asset = selectedAsset else { return }
        let aid = asset.localIdentifier
        persistCurrentRecipeToActiveVersion()
        var list = currentVersions.isEmpty ? loadVersions(for: aid, baseRecipe: recipe) : currentVersions
        let nextNum = list.count + 1
        let activeVersion = list.first(where: { $0.id == currentVersionID })
        let copy = PhotoVersion(name: "Version \(nextNum)", recipe: recipe, aiDenoisePath: activeVersion?.aiDenoisePath, aiDenoiseModel: activeVersion?.aiDenoiseModel)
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
        applyVersionDenoiseOverride(ver, for: aid, triggerRender: false)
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

    func resetVersionsForExternalChange(for assetID: String) {
        UserDefaults.standard.removeObject(forKey: versionsKey(for: assetID))
        UserDefaults.standard.removeObject(forKey: activeVerKey(for: assetID))
        if selectedAsset?.localIdentifier == assetID {
            currentVersions = []
            currentVersionID = nil
        }
    }
}
