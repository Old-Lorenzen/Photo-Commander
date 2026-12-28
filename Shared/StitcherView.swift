import SwiftUI

struct Stitch: Identifiable, Hashable {
    let id = UUID()
    var title: String
    var subtitle: String
    var isCompleted: Bool
}

struct StitcherView: View {
    @State private var query: String = ""
    @State private var stitches: [Stitch] = [
        Stitch(title: "Import photos", subtitle: "Pick 3–5 shots to stitch", isCompleted: false),
        Stitch(title: "Align & crop", subtitle: "Auto alignment with manual tweak", isCompleted: false),
        Stitch(title: "Blend exposure", subtitle: "Balance lighting across frames", isCompleted: false),
        Stitch(title: "Export", subtitle: "Save as JPEG or HEIF", isCompleted: false)
    ]
    @State private var selection: Stitch.ID?
    @State private var showingAddSheet = false

    var filteredStitches: [Stitch] {
        guard !query.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { return stitches }
        return stitches.filter { $0.title.localizedCaseInsensitiveContains(query) || $0.subtitle.localizedCaseInsensitiveContains(query) }
    }

    var body: some View {
        NavigationStack(selection: $selection) {
            content
                .navigationTitle("Stitcher")
                .toolbar {
                    ToolbarItem(placement: .topBarTrailing) {
                        Button {
                            showingAddSheet = true
                        } label: {
                            Label("Add", systemImage: "plus")
                        }
                        .accessibilityIdentifier("add-stitch")
                    }
                }
                .sheet(isPresented: $showingAddSheet) {
                    AddStitchView { newTitle, newSubtitle in
                        let item = Stitch(title: newTitle, subtitle: newSubtitle, isCompleted: false)
                        stitches.insert(item, at: 0)
                    }
                    .presentationDetents([.medium, .large])
                }
                .searchable(text: $query, placement: .navigationBarDrawer, prompt: Text("Search steps"))
        }
    }

    @ViewBuilder
    private var content: some View {
        if filteredStitches.isEmpty {
            ContentUnavailableView(
                "No Results",
                systemImage: "magnifyingglass",
                description: Text("Try a different search or add a new step.")
            )
        } else {
            List(selection: $selection) {
                Section("Workflow") {
                    ForEach(filteredStitches) { stitch in
                        HStack(spacing: 12) {
                            Toggle(isOn: binding(for: stitch)) { EmptyView() }
                                .toggleStyle(.checkmark)
                                .labelsHidden()
                            VStack(alignment: .leading, spacing: 4) {
                                Text(stitch.title)
                                    .font(.headline)
                                Text(stitch.subtitle)
                                    .font(.subheadline)
                                    .foregroundStyle(.secondary)
                            }
                        }
                        .contentShape(Rectangle())
                        .onTapGesture { selection = stitch.id }
                        .swipeActions(edge: .trailing, allowsFullSwipe: true) {
                            Button(role: .destructive) {
                                delete(stitch)
                            } label: {
                                Label("Delete", systemImage: "trash")
                            }
                        }
                    }
                }
            }
        }
    }

    private func binding(for stitch: Stitch) -> Binding<Bool> {
        Binding {
            stitches.first(where: { $0.id == stitch.id })?.isCompleted ?? false
        } set: { newValue in
            if let idx = stitches.firstIndex(where: { $0.id == stitch.id }) {
                stitches[idx].isCompleted = newValue
            }
        }
    }

    private func delete(_ stitch: Stitch) {
        if let idx = stitches.firstIndex(of: stitch) {
            stitches.remove(at: idx)
        }
    }
}

private struct AddStitchView: View {
    @Environment(\.dismiss) private var dismiss
    @State private var title: String = ""
    @State private var subtitle: String = ""

    var onAdd: (String, String) -> Void

    var body: some View {
        NavigationStack {
            Form {
                Section("Details") {
                    TextField("Title", text: $title)
                    TextField("Subtitle", text: $subtitle)
                }
            }
            .navigationTitle("New Step")
            .toolbar {
                ToolbarItem(placement: .cancellationAction) { Button("Cancel") { dismiss() } }
                ToolbarItem(placement: .confirmationAction) {
                    Button("Add") {
                        onAdd(title.trimmingCharacters(in: .whitespacesAndNewlines),
                              subtitle.trimmingCharacters(in: .whitespacesAndNewlines))
                        dismiss()
                    }
                    .disabled(title.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
                }
            }
        }
    }
}

#Preview("StitcherView") {
    StitcherView()
}
