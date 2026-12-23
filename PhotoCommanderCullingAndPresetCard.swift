import SwiftUI

struct UserPresetsInspectorCard: View {
    @ObservedObject var store: LibraryStore
    @ObservedObject private var presetStore = PhotoCommanderUserPresetsStore.shared
    @Binding var expanded: Bool
    @State private var newName = ""

    var body: some View {
        ApplePhotosSection(title: "User Presets & Quick Cull", systemImage: "bookmark.circle.fill", isActive: !presetStore.presets.isEmpty, isExpanded: $expanded) {
            VStack(alignment: .leading, spacing: 8) {
                HStack(spacing: 6) {
                    TextField("New preset name...", text: $newName).textFieldStyle(.roundedBorder).controlSize(.small)
                    Button("Save") {
                        let clean = newName.trimmingCharacters(in: .whitespaces)
                        guard !clean.isEmpty else { return }
                        presetStore.addPreset(name: clean, recipe: store.recipe, previewCI: store.proxyCIImage, context: store.ciContext)
                        newName = ""
                    }.controlSize(.small).disabled(store.selectedAsset == nil || newName.trimmingCharacters(in: .whitespaces).isEmpty)
                }
                ForEach(presetStore.presets) { preset in
                    HStack {
                        Button(preset.name) { store.applyUserPreset(preset) }.buttonStyle(.plain).font(.caption)
                        Spacer()
                        Button(action: { presetStore.deletePreset(preset.id) }) { Image(systemName: "trash").font(.caption2).foregroundColor(.secondary) }.buttonStyle(.plain)
                    }
                }
            }
        }
    
        .onReceive(NotificationCenter.default.publisher(for: NSNotification.Name("SetAllInspectorSections"))) {
            if let open = $0.object as? Bool { expanded = open }
        }
    }
}

extension LibraryStore {
    func cullPickAndAdvance() {
        setRating(max(1, recipe.rating))
        let nav = filteredGridAssets.isEmpty ? assets : filteredGridAssets
        if let cur = selectedAsset, let idx = nav.firstIndex(where: { $0.localIdentifier == cur.localIdentifier }), idx + 1 < nav.count {
            selectedAssetIDs = [nav[idx + 1].localIdentifier]; selectAsset(nav[idx + 1])
        }
    }
    func cullRejectAndAdvance() {
        if !recipe.isRejected { toggleReject() }
        let nav = filteredGridAssets.isEmpty ? assets : filteredGridAssets
        if let cur = selectedAsset, let idx = nav.firstIndex(where: { $0.localIdentifier == cur.localIdentifier }), idx + 1 < nav.count {
            selectedAssetIDs = [nav[idx + 1].localIdentifier]; selectAsset(nav[idx + 1])
        }
    }
}
