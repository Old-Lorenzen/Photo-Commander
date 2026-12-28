# 1. ApertureEngine.swift: brug gemt brugernavn i exifInfo.fileName ved åbning
pe = "/Users/henrik/ApertureStudio/ApertureEngine.swift"
se = open(pe).read()
se = se.replace(
    "self.exifInfo = readExifMetadata(from: url)",
    """self.exifInfo = readExifMetadata(from: url)
                if let custom = UserDefaults.standard.string(forKey: "ApertureCustomName_" + asset.localIdentifier), !custom.isEmpty {
                    self.exifInfo.fileName = custom
                }""",
    1
)
open(pe, "w").write(se)

# 2. AperturePhotoKitTools.swift: tilføj Rename-felt + Rename Selected dialog i PhotoKitMetadataToolsSection
pk = "/Users/henrik/ApertureStudio/AperturePhotoKitTools.swift"
sk = open(pk).read()

sk = sk.replace(
    "@State private var showOCRSheet: Bool = false",
    "@State private var showOCRSheet: Bool = false\n    @State private var renameInput: String = \"\""
)

old_tools_hdr = """                Text("PHOTOKIT TOOLS")
                    .font(.caption2.bold())
                    .foregroundColor(.orange)"""

new_tools_hdr = """                Text("PHOTOKIT TOOLS")
                    .font(.caption2.bold())
                    .foregroundColor(.orange)

                HStack(spacing: 6) {
                    TextField("Photo Name", text: $renameInput)
                        .textFieldStyle(.roundedBorder)
                        .controlSize(.small)
                        .onSubmit {
                            store.renameSelectedAssets(baseName: renameInput)
                        }
                    Button(store.selectedAssetIDs.count > 1 ? "Batch Rename (\\(store.selectedAssetIDs.count))" : "Rename") {
                        store.renameSelectedAssets(baseName: renameInput)
                    }
                    .buttonStyle(.bordered).controlSize(.small)
                }"""

assert old_tools_hdr in sk, "Kunne ikke finde PHOTOKIT TOOLS"
sk = sk.replace(old_tools_hdr, new_tools_hdr, 1)

sk = sk.replace(
    "guard let a = store.selectedAsset else { return }",
    "guard let a = store.selectedAsset else { return }\n        renameInput = store.customDisplayName(for: a)",
    1
)
open(pk, "w").write(sk)

# 3. ApertureMain.swift: tilføj Rename Photo(s)... i højreklik-menuen + Rename modal sheet
pm = "/Users/henrik/ApertureStudio/ApertureMain.swift"
sm = open(pm).read()

sm = sm.replace(
    "@State private var showAutoStackSheet = false",
    "@State private var showAutoStackSheet = false\n    @State private var showPhotoRenameSheet = false\n    @State private var photoRenameText = \"\""
)

sm = sm.replace(
    'Button("Edit Photo") { store.selectAsset(asset); isEditing = true; inspectorTab = .adjustments }',
    '''Button("Edit Photo") { store.selectAsset(asset); isEditing = true; inspectorTab = .adjustments }
                    Button(action: {
                        if !store.selectedAssetIDs.contains(asset.localIdentifier) {
                            store.selectedAssetIDs = [asset.localIdentifier]
                            store.selectAsset(asset)
                        }
                        photoRenameText = store.customDisplayName(for: asset)
                        showPhotoRenameSheet = true
                    }) {
                        Label(store.selectedAssetIDs.count > 1 ? "Rename \\(store.selectedAssetIDs.count) Photos..." : "Rename Photo...", systemImage: "pencil")
                    }'''
)

sm = sm.replace(
    ".sheet(isPresented: $showAutoStackSheet) {",
    """.sheet(isPresented: $showPhotoRenameSheet) {
            VStack(alignment: .leading, spacing: 14) {
                let count = max(1, store.selectedAssetIDs.count)
                Label(count > 1 ? "Batch Rename \\(count) Photos" : "Rename Photo", systemImage: "pencil")
                    .font(.headline).foregroundColor(.orange)
                Text(count > 1 ? "Photos will be numbered sequentially (e.g. Name_001, Name_002):" : "Enter a new name for this photo:")
                    .font(.caption).foregroundColor(.secondary)
                TextField("New photo name", text: $photoRenameText)
                    .textFieldStyle(.roundedBorder)
                    .onSubmit {
                        store.renameSelectedAssets(baseName: photoRenameText)
                        showPhotoRenameSheet = false
                    }
                HStack {
                    Spacer()
                    Button("Cancel") { showPhotoRenameSheet = false }
                    Button("Save Name") {
                        store.renameSelectedAssets(baseName: photoRenameText)
                        showPhotoRenameSheet = false
                    }
                    .buttonStyle(.borderedProminent).tint(.orange)
                }
            }
            .padding(20)
            .frame(width: 380)
        }
        .sheet(isPresented: $showAutoStackSheet) {""",
    1
)
open(pm, "w").write(sm)
print("Rename Photo(s) koblet ind i hele appen!")
