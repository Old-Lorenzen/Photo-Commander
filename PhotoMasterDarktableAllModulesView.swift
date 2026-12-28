import SwiftUI

struct DarktableAll83SchemaModulesView: View {
    @ObservedObject var store: LibraryStore
    @ObservedObject var dt = DarktableEmbeddedEngine.shared
    @ObservedObject var schema = DarktableSchemaStore.shared

    var filtered: [DTIOPModuleSpec] {
        let q = dt.searchQuery.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        if q.isEmpty { return schema.modules }
        return schema.modules.filter { $0.id.lowercased().contains(q) || $0.fields.contains { $0.label.lowercased().contains(q) } }
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack {
                Text(qLabel).font(.caption2).foregroundColor(.secondary)
                Spacer()
            }
            ForEach(filtered) { mod in
                DarktableModuleCard(id: mod.id, title: mod.id, dt: dt, store: store) {
                    let sliders = mod.fields.filter { $0.hasRange && $0.max > $0.min }
                    if sliders.isEmpty {
                        Text("\(mod.fields.count) C parameters · v\(mod.version) · \(mod.struct_size) bytes")
                            .font(.caption2).foregroundColor(.secondary)
                    } else {
                        ForEach(sliders) { f in
                            HStack(spacing: 6) {
                                Text(f.label).font(.caption2).frame(width: 96, alignment: .leading).lineLimit(1)
                                Slider(value: Binding(
                                    get: { schema.value(mod: mod.id, field: f.name, fallback: f.default) },
                                    set: { schema.setValue(mod: mod.id, field: f.name, $0); dt.enabledModules.insert(mod.id); dt.syncAndRender(store, interactive: true) }
                                ), in: f.min...f.max) { editing in
                                    if !editing { dt.syncAndRender(store, interactive: false) }
                                }.controlSize(.mini).tint(.orange)
                                Text(String(format: "%.2f", schema.value(mod: mod.id, field: f.name, fallback: f.default)))
                                    .font(.caption2.monospacedDigit()).frame(width: 38, alignment: .trailing)
                            }
                        }
                    }
                }
            }
        }
    }

    private var qLabel: String {
        let q = dt.searchQuery.trimmingCharacters(in: .whitespacesAndNewlines)
        if q.isEmpty { return "\(filtered.count) C modules (all)" }
        return "\(filtered.count) matching C modules"
    }
}
