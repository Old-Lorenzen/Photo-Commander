import SwiftUI
import Photos

struct PhotoStack: Codable, Identifiable, Equatable {
    var id: UUID = UUID()
    var pickID: String
    var memberIDs: [String]
    var isCollapsed: Bool = true
}

extension LibraryStore {
    func loadPhotoStacks() -> [PhotoStack] {
        guard let data = UserDefaults.standard.data(forKey: "AperturePhotoStacks_v1"),
              let arr = try? JSONDecoder().decode([PhotoStack].self, from: data) else { return [] }
        return arr
    }

    func rebuildStackIndex(_ stacks: [PhotoStack]) {
        var map: [String: PhotoStack] = [:]
        for st in stacks { for m in st.memberIDs { map[m] = st } }
        stackByMemberID = map
    }
    func savePhotoStacks(_ stacks: [PhotoStack]) {
        photoStacks = stacks
        rebuildStackIndex(stacks)
        if let data = try? JSONEncoder().encode(stacks) {
            UserDefaults.standard.set(data, forKey: "AperturePhotoStacks_v1")
        }
    }

    func stackForAsset(_ id: String) -> PhotoStack? { stackByMemberID[id] }

    func stackSelectedAssets() {
        let ordered = assets.filter { selectedAssetIDs.contains($0.localIdentifier) }.map(\.localIdentifier)
        guard ordered.count >= 2, let firstID = ordered.first else { statusText = "Select at least 2 photos"; return }
        var stacks = photoStacks
        for idx in stacks.indices {
            stacks[idx].memberIDs.removeAll { ordered.contains($0) }
            if let first = stacks[idx].memberIDs.first, !stacks[idx].memberIDs.contains(stacks[idx].pickID) {
                stacks[idx].pickID = first
            }
        }
        stacks.removeAll { $0.memberIDs.count < 2 }
        let pick = selectedAsset.map(\.localIdentifier).flatMap { ordered.contains($0) ? $0 : nil } ?? firstID
        stacks.append(PhotoStack(pickID: pick, memberIDs: ordered, isCollapsed: true))
        savePhotoStacks(stacks)
        selectedAssetIDs = [pick]
        statusText = "Stacked \(ordered.count) photos"
    }
    func unstackAsset(_ assetID: String) {
        var stacks = photoStacks
        stacks.removeAll { st in st.memberIDs.contains(assetID) }
        savePhotoStacks(stacks)
        statusText = "Unstacked"
    }

    func unstackSelectedAssets() {
        let targets = isAllSelected ? assets.map(\.localIdentifier) : (selectedAssetIDs.isEmpty ? (selectedAsset.map { [$0.localIdentifier] } ?? []) : Array(selectedAssetIDs))
        var stacks = photoStacks
        stacks.removeAll { st in st.memberIDs.contains { targets.contains($0) } }
        savePhotoStacks(stacks)
        statusText = "Unstacked"
    }

    func toggleStackCollapsed(_ stackID: UUID) {
        guard let idx = photoStacks.firstIndex(where: { $0.id == stackID }) else { return }
        var stacks = photoStacks; stacks[idx].isCollapsed.toggle()
        savePhotoStacks(stacks)
    }

    func createResultStack(resultID: String, sourceIDs: [String]) {
        let allIDs = [resultID] + sourceIDs.filter { $0 != resultID }
        guard allIDs.count >= 2 else { return }
        var stacks = photoStacks
        for idx in stacks.indices {
            stacks[idx].memberIDs.removeAll { allIDs.contains($0) }
            if let first = stacks[idx].memberIDs.first, !stacks[idx].memberIDs.contains(stacks[idx].pickID) {
                stacks[idx].pickID = first
            }
        }
        stacks.removeAll { $0.memberIDs.count < 2 }
        stacks.append(PhotoStack(pickID: resultID, memberIDs: allIDs, isCollapsed: true))
        savePhotoStacks(stacks)
        selectedAssetIDs = [resultID]
    }

    func promoteToStackPick(_ assetID: String) {
        guard let idx = photoStacks.firstIndex(where: { $0.memberIDs.contains(assetID) }) else { return }
        var stacks = photoStacks; stacks[idx].pickID = assetID
        savePhotoStacks(stacks)
        statusText = "Set as Stack Pick"
    }

    func autoStackByTime(maxGapSeconds: Double) {
        let sorted = assets.sorted { ($0.creationDate ?? .distantPast) < ($1.creationDate ?? .distantPast) }
        guard sorted.count >= 2, let firstAsset = sorted.first else { return }
        var newStacks: [PhotoStack] = []
        var group: [PHAsset] = [firstAsset]
        for i in 1..<sorted.count {
            let prev = sorted[i - 1].creationDate ?? .distantPast
            let curr = sorted[i].creationDate ?? .distantPast
            if abs(curr.timeIntervalSince(prev)) <= maxGapSeconds { group.append(sorted[i]) }
            else {
                if group.count >= 2, let p = group.first { newStacks.append(PhotoStack(pickID: p.localIdentifier, memberIDs: group.map(\.localIdentifier), isCollapsed: true)) }
                group = [sorted[i]]
            }
        }
        if group.count >= 2, let p = group.first { newStacks.append(PhotoStack(pickID: p.localIdentifier, memberIDs: group.map(\.localIdentifier), isCollapsed: true)) }
        let currentIDs = Set(assets.map(\.localIdentifier))
        var kept = photoStacks.filter { st in !st.memberIDs.contains { currentIDs.contains($0) } }
        kept.append(contentsOf: newStacks)
        savePhotoStacks(kept)
        statusText = "Created \(newStacks.count) stacks (≤\(Int(maxGapSeconds))s)"
    }

    func pruneDeletedAssetsFromStacks(_ removedIDs: [String]) {
        let rem = Set(removedIDs)
        guard !rem.isEmpty, !photoStacks.isEmpty else { return }
        var stacks = photoStacks
        for idx in stacks.indices {
            stacks[idx].memberIDs.removeAll { rem.contains($0) }
            if let first = stacks[idx].memberIDs.first, !stacks[idx].memberIDs.contains(stacks[idx].pickID) {
                stacks[idx].pickID = first
            }
        }
        stacks.removeAll { $0.memberIDs.count < 2 }
        if stacks != photoStacks { savePhotoStacks(stacks) }
    }
}
