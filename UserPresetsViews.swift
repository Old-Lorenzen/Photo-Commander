import SwiftUI

struct DarktableUserPresetsCard: View {
    @ObservedObject var store: LibraryStore
    @ObservedObject var dt = DarktableEmbeddedEngine.shared
    @ObservedObject var presetsStore = UserPresetsStore.shared
    @State private var newPresetName: String = ""
    @State private var isExpanded: Bool = true

    var body: some View {
        VStack(alignment: .leading, spacing: 7) {
            HStack(spacing: 6) {
                Image(systemName: "slider.horizontal.2.square.on.square").font(.system(size: 11, weight: .semibold)).foregroundColor(.orange)
                Text("user presets").font(.system(size: 11, weight: .semibold)).foregroundColor(.primary)
                Spacer()
                Text("\(presetsStore.presets.count)").font(.system(size: 10, design: .monospaced)).foregroundColor(.secondary)
                Button { withAnimation(.easeInOut(duration: 0.15)) { isExpanded.toggle() } } label: {
                    Image(systemName: isExpanded ? "chevron.down" : "chevron.right").font(.system(size: 10, weight: .semibold)).foregroundColor(.secondary)
                }.buttonStyle(.plain)
            }
            if isExpanded {
                HStack(spacing: 5) {
                    TextField("New preset name…", text: $newPresetName).textFieldStyle(.roundedBorder).font(.system(size: 11))
                    Button("Save") {
                        presetsStore.saveCurrentRecipe(name: newPresetName, from: store)
                        newPresetName = ""
                    }
                    .buttonStyle(.borderedProminent).tint(.orange).controlSize(.mini)
                    .disabled(newPresetName.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
                }
                if presetsStore.presets.isEmpty {
                    Text("Adjust your modules, then save your own reusable preset above.").font(.caption2).foregroundColor(.secondary)
                } else {
                    ForEach(presetsStore.presets) { preset in
                        HStack(spacing: 6) {
                            Button { presetsStore.applyPreset(preset, to: store, dt: dt) } label: {
                                HStack(spacing: 5) {
                                    Image(systemName: "sparkles").font(.system(size: 10)).foregroundColor(.orange)
                                    Text(preset.name).font(.system(size: 11, weight: .medium)).foregroundColor(.primary).lineLimit(1)
                                    Spacer()
                                    Text("Apply").font(.system(size: 9.5, weight: .semibold)).foregroundColor(.orange)
                                }
                                .padding(.horizontal, 8).padding(.vertical, 4).background(Color.white.opacity(0.06)).cornerRadius(6)
                            }.buttonStyle(.plain)
                            Button { presetsStore.deletePreset(id: preset.id) } label: {
                                Image(systemName: "xmark").font(.system(size: 9, weight: .bold)).foregroundColor(.secondary).padding(5)
                            }.buttonStyle(.plain)
                        }
                    }
                }
            }
        }
        .padding(9)
        .background(Color.white.opacity(0.045), in: RoundedRectangle(cornerRadius: 9, style: .continuous))
        .overlay(RoundedRectangle(cornerRadius: 9, style: .continuous).stroke(Color.white.opacity(0.08), lineWidth: 1))
    }
}

struct SettingsEditModulesTabView: View {
    @ObservedObject var vis = DarktableModuleVisibilityStore.shared
    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack {
                Text("Choose which editing modules appear in the inspector:").font(.headline)
                Spacer()
                Button("Show All") { vis.showAll() }
                Button("Essential Only") { vis.setEssentialOnly() }
            }
            Text("Hidden modules stay out of the inspector rail, but can still be found anytime via module search.").font(.caption).foregroundStyle(.secondary)
            ScrollView {
                VStack(alignment: .leading, spacing: 12) {
                    ForEach(["Tone", "Color", "Detail & Optics", "AI & Effects"], id: \.self) { grp in
                        VStack(alignment: .leading, spacing: 6) {
                            Text(grp).font(.subheadline.bold()).foregroundStyle(.orange)
                            ForEach(DarktableModuleVisibilityStore.allModules.filter { $0.group == grp }) { mod in
                                Toggle(mod.title, isOn: Binding(get: { vis.isVisible(mod.id) }, set: { vis.setVisible(mod.id, $0) }))
                            }
                        }
                        .padding(10).frame(maxWidth: .infinity, alignment: .leading).background(Color.primary.opacity(0.04)).cornerRadius(8)
                    }
                }
            }
        }.padding(20)
    }
}
