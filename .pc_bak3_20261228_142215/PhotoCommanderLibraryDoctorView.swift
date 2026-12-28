import SwiftUI

struct PhotoCommanderLibraryDoctorView: View {
    @StateObject private var vm = PhotoCommanderLibraryDoctorModel()
    @Environment(\.dismiss) private var dismiss
    @State private var confirmForceAll = false
    @State private var confirmTrashMissing = false

    private let statColumns = [
        GridItem(.adaptive(minimum: 110, maximum: 180), spacing: 8)
    ]

    var body: some View {
        VStack(spacing: 14) {
            HStack(spacing: 10) {
                Image(systemName: "stethoscope")
                    .font(.system(size: 22, weight: .semibold))
                    .foregroundStyle(.blue)
                VStack(alignment: .leading, spacing: 2) {
                    Text("Library Health & Preview Rebuild")
                        .font(.headline)
                        .lineLimit(1)
                    Text(vm.libraryPath)
                        .font(.caption)
                        .foregroundStyle(.secondary)
                        .lineLimit(1)
                        .truncationMode(.middle)
                }
                Spacer(minLength: 8)
                Button("Close") { dismiss() }
                    .keyboardShortcut(.cancelAction)
                    .fixedSize()
            }

            LazyVGrid(columns: statColumns, spacing: 8) {
                DoctorStatBox(title: "SQLite", value: vm.dbIntegrity, color: vm.dbIntegrity.lowercased() == "ok" ? .green : .orange)
                DoctorStatBox(title: "Aktiver", value: "\(vm.totalAssets)", color: .blue)
                DoctorStatBox(title: "Mangl. Original", value: "\(vm.missingOriginals.count)", color: vm.missingOriginals.isEmpty ? .green : .red)
                DoctorStatBox(title: "Mangl. Preview", value: "\(vm.missingPreviews.count)", color: vm.missingPreviews.isEmpty ? .green : .orange)
                DoctorStatBox(title: "Orphaned", value: "\(vm.orphanFiles.count)", color: vm.orphanFiles.isEmpty ? .green : .purple)
            }

            VStack(spacing: 8) {
                HStack(spacing: 8) {
                    Button {
                        vm.runDiagnostics()
                    } label: {
                        Label("Scan Bibliotek", systemImage: "magnifyingglass")
                            .frame(maxWidth: .infinity)
                    }
                    .buttonStyle(.borderedProminent)
                    .disabled(vm.isScanning || vm.isRebuilding)

                    Button {
                        vm.rebuildPreviews(forceAll: false)
                    } label: {
                        Label("Rebuild Manglende (\(vm.missingPreviews.count))", systemImage: "photo.badge.arrow.down")
                            .frame(maxWidth: .infinity)
                    }
                    .buttonStyle(.bordered)
                    .tint(.orange)
                    .disabled(vm.isScanning || vm.isRebuilding || vm.missingPreviews.isEmpty)
                }

                HStack(spacing: 8) {
                    Button {
                        confirmForceAll = true
                    } label: {
                        Label("Rebuild All Previews", systemImage: "arrow.triangle.2.circlepath")
                            .frame(maxWidth: .infinity)
                    }
                    .buttonStyle(.bordered)
                    .disabled(vm.isScanning || vm.isRebuilding || vm.allAssetsForRebuild.isEmpty)

                    Button {
                        vm.collectMissingOriginalsToAlbum()
                    } label: {
                        Label("Lav album med manglende (\(vm.missingOriginals.count))", systemImage: "rectangle.stack.badge.plus")
                            .frame(maxWidth: .infinity)
                    }
                    .buttonStyle(.bordered)
                    .tint(.red)
                    .disabled(vm.isScanning || vm.isRebuilding || vm.missingOriginals.isEmpty)
                }

                HStack(spacing: 8) {
                    Button {
                        confirmTrashMissing = true
                    } label: {
                        Label("Move Missing to Trash", systemImage: "trash")
                            .frame(maxWidth: .infinity)
                    }
                    .buttonStyle(.bordered)
                    .tint(.red)
                    .disabled(vm.isScanning || vm.isRebuilding || vm.missingOriginals.isEmpty)

                    Button {
                        vm.exportMissingDiagnosticsCSV()
                    } label: {
                        Label("Export Missing CSV", systemImage: "tablecells")
                            .frame(maxWidth: .infinity)
                    }
                    .buttonStyle(.bordered)
                    .disabled(vm.isScanning || (vm.missingOriginals.isEmpty && vm.missingPreviews.isEmpty && vm.orphanFiles.isEmpty))
                }

                HStack(spacing: 8) {
                    Button {
                        vm.rescueOrphans()
                    } label: {
                        Label("Red Filer (\(vm.orphanFiles.count))", systemImage: "externaldrive.badge.plus")
                            .frame(maxWidth: .infinity)
                    }
                    .buttonStyle(.bordered)
                    .disabled(vm.isScanning || vm.isRebuilding || vm.orphanFiles.isEmpty)
                }
            }

            if vm.isScanning || vm.isRebuilding {
                ProgressView(value: vm.progress)
            }

            Text(vm.statusText)
                .font(.caption)
                .foregroundStyle(.secondary)
                .lineLimit(2)
                .frame(maxWidth: .infinity, alignment: .leading)

            List {
                if !vm.missingOriginals.isEmpty {
                    Section("Manglende Originalfiler (\(vm.missingOriginals.count))") {
                        ForEach(vm.missingOriginals.prefix(200)) { item in
                            VStack(alignment: .leading, spacing: 2) {
                                Text(item.title).font(.subheadline.bold())
                                Text(item.path).font(.caption2).foregroundStyle(.secondary)
                            }
                        }
                        if vm.missingOriginals.count > 200 {
                            Text("Showing first 200 of \(vm.missingOriginals.count)").font(.caption2).foregroundStyle(.secondary)
                        }
                    }
                }
                if !vm.missingPreviews.isEmpty {
                    Section("Manglende Previews (\(vm.missingPreviews.count))") {
                        ForEach(vm.missingPreviews.prefix(200)) { item in
                            VStack(alignment: .leading, spacing: 2) {
                                Text(item.title).font(.subheadline.bold())
                                Text(item.path).font(.caption2).foregroundStyle(.secondary)
                            }
                        }
                        if vm.missingPreviews.count > 200 {
                            Text("Showing first 200 of \(vm.missingPreviews.count)").font(.caption2).foregroundStyle(.secondary)
                        }
                    }
                }
                if !vm.orphanFiles.isEmpty {
                    Section("Orphaned Files (\(vm.orphanFiles.count))") {
                        ForEach(vm.orphanFiles.prefix(200)) { item in
                            VStack(alignment: .leading, spacing: 2) {
                                Text(item.title).font(.subheadline.bold())
                                Text(item.path).font(.caption2).foregroundStyle(.secondary)
                            }
                        }
                    }
                }
                Section("Diagnostik Log") {
                    ForEach(Array(vm.logMessages.suffix(200).enumerated()), id: \.offset) { _, msg in
                        Text(msg)
                            .font(.system(.caption2, design: .monospaced))
                            .fixedSize(horizontal: false, vertical: true)
                            .textSelection(.enabled)
                    }
                }
            }
            .listStyle(.inset)
        }
        .padding(16)
        .frame(minWidth: 520, idealWidth: 660, maxWidth: 740, minHeight: 480, idealHeight: 540)
        .onAppear { vm.runDiagnostics() }
        .alert("Rebuild ALL previews?", isPresented: $confirmForceAll) {
            Button("Cancel", role: .cancel) {}
            Button("Rebuild All (\(vm.allAssetsForRebuild.count))", role: .destructive) {
                vm.rebuildPreviews(forceAll: true)
            }
        } message: {
            Text("This overwrites all existing thumbnails in resources/derivatives/ with fresh 1024px previews. Close Apple Photos first.")
        }
        .alert("Move missing originals to Apple Photos Trash?", isPresented: $confirmTrashMissing) {
            Button("Cancel", role: .cancel) {}
            Button("Move to Recently Deleted (\(vm.missingOriginals.count))", role: .destructive) {
                vm.trashMissingUserLibraryAssets()
            }
        } message: {
            Text("Only user-library assets with genuinely absent local originals are moved via PhotoKit to Apple Photos Recently Deleted. Healthy iCloud-only photos and small cached previews are never deleted; permanent removal must be done in Apple Photos.")
        }
    }
}

private struct DoctorStatBox: View {
    let title: String
    let value: String
    let color: Color

    var body: some View {
        VStack(spacing: 3) {
            Text(value)
                .font(.headline.bold())
                .foregroundStyle(color)
                .lineLimit(1)
                .minimumScaleFactor(0.8)
            Text(title)
                .font(.caption2)
                .foregroundStyle(.secondary)
                .lineLimit(1)
        }
        .frame(maxWidth: .infinity)
        .padding(.vertical, 8)
        .padding(.horizontal, 6)
        .background(Color(nsColor: .controlBackgroundColor))
        .cornerRadius(6)
    }
}
