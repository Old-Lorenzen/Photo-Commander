import SwiftUI

struct LensProfilePickerSheet: View {
    @ObservedObject var store: LibraryStore
    @State var query: String
    @Binding var isPresented: Bool
    @State private var selectedMaker: String = "All"

    init(store: LibraryStore, initialQuery: String, isPresented: Binding<Bool>) {
        self.store = store
        self._query = State(initialValue: initialQuery)
        self._isPresented = isPresented
    }

    private var filteredEntries: [LensCatalogEntry] {
        let all = GreycardLensCatalog.shared.entries
        let tokens = query.lowercased().split(whereSeparator: { !$0.isLetter && !$0.isNumber }).map(String.init)
        return all.filter { e in
            if selectedMaker != "All" && e.maker != selectedMaker { return false }
            if tokens.isEmpty { return true }
            let hay = "\(e.maker) \(e.model)".lowercased()
            return tokens.allSatisfy { hay.contains($0) }
        }
    }

    var body: some View {
        VStack(spacing: 10) {
            HStack {
                Text("Select Lens Profile").font(.headline)
                Spacer()
                Button("Auto (EXIF)") { store.recipe.gc.lens.chosen = nil; store.renderPreview(); isPresented = false }.buttonStyle(.bordered)
                Button("Close") { isPresented = false }.buttonStyle(.borderedProminent).tint(.orange)
            }
            HStack(spacing: 8) {
                TextField("Search lens (e.g. Nikkor 24-70, RF 50mm)...", text: $query).textFieldStyle(.roundedBorder)
                Picker("Maker", selection: $selectedMaker) {
                    Text("All Makers").tag("All")
                    ForEach(GreycardLensCatalog.shared.makers, id: \.self) { Text($0).tag($0) }
                }.frame(width: 170)
            }
            Text("EXIF Lens: \(store.exifInfo.lens) • Showing \(filteredEntries.count) profiles")
                .font(.caption).foregroundColor(.secondary).frame(maxWidth: .infinity, alignment: .leading)
            List(filteredEntries) { entry in
                Button(action: {
                    store.recipe.gc.lens.enabled = true
                    store.recipe.gc.lens.profile = true
                    store.recipe.gc.lens.chosen = GreycardEdit.GcLensChoice(database: entry.model, lcp: nil)
                    if !store.recipe.gc.lens.distortion && !store.recipe.gc.lens.chromatic_aberration && !store.recipe.gc.lens.vignetting {
                        store.recipe.gc.lens.distortion = true
                        store.recipe.gc.lens.chromatic_aberration = true
                        store.recipe.gc.lens.vignetting = true
                    }
                    store.renderPreview()
                    isPresented = false
                }) {
                    HStack {
                        VStack(alignment: .leading, spacing: 2) {
                            Text(entry.model).font(.system(size: 12, weight: .medium))
                            Text(entry.maker).font(.caption2).foregroundColor(.secondary)
                        }
                        Spacer()
                        if store.recipe.gc.lens.chosen?.database == entry.model {
                            Image(systemName: "checkmark.circle.fill").foregroundColor(.orange)
                        }
                    }.contentShape(Rectangle())
                }.buttonStyle(.plain)
            }.frame(minHeight: 340)
        }.padding(14).frame(width: 560, height: 480)
    }
}
