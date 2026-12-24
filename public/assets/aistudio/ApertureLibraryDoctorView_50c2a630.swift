import SwiftUI

struct ApertureLibraryDoctorView: View {
    @StateObject private var vm = ApertureLibraryDoctorModel()
    @Environment(\.dismiss) private var dismiss
    @State private var confirmForceAll = false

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
                Button("Luk") { dismiss() }
                    .keyboardShortcut(.cancelAction)
                    .fixedSize()
            }

            LazyVGrid(columns: statColumns, spacing: 8) {
                DoctorStatBox(title: "SQLite", value: vm.dbIntegrity, color: vm.dbIntegrity.lowercased() == "ok" ? .green : .orange)
                DoctorStatBox(title: "Aktiver", value: "\(vm.totalAssets)", color: .blue)
                DoctorStatBox(title: "Mangl. Original", value: "\(vm.missingOriginals.count)", color: vm.missingOriginals.isEmpty ? .green : .red)
                DoctorStatBox(title: "Mangl. Preview", value: "\(vm.missingPreviews.count)", color: vm.missingPreviews.isEmpty ? .green : .orange)
                DoctorStatBox(title: "Forældreløse", value: "\(vm.orphanFiles.count)", color: vm.orphanFiles.isEmpty ? .green : .purple)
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
                        Label("Rebuild Alle Previews", systemImage: "arrow.triangle.2.circlepath")
                            .frame(maxWidth: .infinity)
                    }
                    .buttonStyle(.bordered)
                    .disabled(vm.isScanning || vm.isRebuilding || vm.allAssetsForRebuild.isEmpty)

                    Button {
                        vm.rescueOrphans()
                    } label: {
                        Label("Red Filer (\(vm.orphanFiles.count))", systemImage: "externaldrive.badge.plus")
                            .frame(maxWidth: .infinity)
                    }
                    .buttonStyle(.bordered)
                    .disabled(vm.orphanFiles.isEmpty)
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
                        ForEach(vm.missingOriginals) { item in
                            VStack(alignment: .leading, spacing: 2) {
                                Text(item.title).font(.subheadline.bold())
                                Text(item.path).font(.caption2).foregroundStyle(.secondary)
                            }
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
                    }
                }
                if !vm.orphanFiles.isEmpty {
                    Section("Forældreløse Filer (\(vm.orphanFiles.count))") {
                        ForEach(vm.orphanFiles.prefix(200)) { item in
                            VStack(alignment: .leading, spacing: 2) {
                                Text(item.title).font(.subheadline.bold())
                                Text(item.path).font(.caption2).foregroundStyle(.secondary)
                            }
                        }
                    }
                }
                Section("Diagnostik Log") {
                    ForEach(vm.logMessages, id: \.self) { msg in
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
        .alert("Genopbyg ALLE previews?", isPresented: $confirmForceAll) {
            Button("Annuller", role: .cancel) {}
            Button("Rebuild Alle (\(vm.allAssetsForRebuild.count))", role: .destructive) {
                vm.rebuildPreviews(forceAll: true)
            }
        } message: {
            Text("Dette overskriver alle eksisterende thumbnails i resources/derivatives/ med friske 1024px previews. Luk Apple Fotos først.")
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
