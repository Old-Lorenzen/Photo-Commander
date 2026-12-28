# 1. Tilføj Live Text (OCR) knap + popup i PhotoKitMetadataToolsSection (AperturePhotoKitTools.swift)
p1 = "/Users/henrik/ApertureStudio/AperturePhotoKitTools.swift"
s1 = open(p1).read()

s1 = s1.replace(
    "@State private var liveKeyPos: Double = 0.5",
    "@State private var liveKeyPos: Double = 0.5\n    @State private var detectedOCRText: String = \"\"\n    @State private var showOCRSheet: Bool = false"
)

old_export = """                    Button(action: { store.exportUnmodifiedOriginals() }) {
                        Label("Export Original", systemImage: "square.and.arrow.up.on.square")
                            .font(.caption)
                    }
                    .buttonStyle(.bordered).controlSize(.small)
                }"""

new_export = """                    Button(action: { store.exportUnmodifiedOriginals() }) {
                        Label("Export Original", systemImage: "square.and.arrow.up.on.square")
                            .font(.caption)
                    }
                    .buttonStyle(.bordered).controlSize(.small)
                }

                HStack(spacing: 6) {
                    Button(action: {
                        store.extractLiveTextFromSelectedAsset { txt in
                            if !txt.isEmpty {
                                detectedOCRText = txt
                                showOCRSheet = true
                            }
                        }
                    }) {
                        Label("Live Text (OCR)", systemImage: "text.viewfinder")
                            .font(.caption)
                    }
                    .buttonStyle(.bordered).controlSize(.small)

                    Button(action: { store.autoStraightenHorizon() }) {
                        Label("Auto-Straighten", systemImage: "level")
                            .font(.caption)
                    }
                    .buttonStyle(.bordered).controlSize(.small)
                }"""

assert old_export in s1, "Kunne ikke finde Export Original"
s1 = s1.replace(old_export, new_export, 1)

s1 = s1.replace(
    "    private func syncFromAsset() {",
    """        .sheet(isPresented: $showOCRSheet) {
            VStack(alignment: .leading, spacing: 12) {
                HStack {
                    Label("Detected Live Text (Copied to Clipboard)", systemImage: "text.viewfinder")
                        .font(.headline).foregroundColor(.orange)
                    Spacer()
                    Button("Close") { showOCRSheet = false }
                }
                TextEditor(text: .constant(detectedOCRText))
                    .font(.body)
                    .frame(width: 480, height: 240)
            }
            .padding(18)
        }
    }

    private func syncFromAsset() {""",
    1
)
# Fjern den ene ekstra '}' før private func syncFromAsset
s1 = s1.replace("            .padding(18)\n        }\n    }\n\n    private func syncFromAsset()", "            .padding(18)\n        }\n\n    private func syncFromAsset()", 1)
open(p1, "w").write(s1)

# 2. Tilføj Auto-Straighten knap lige ved Straighten slideren i ApertureViews.swift
p2 = "/Users/henrik/ApertureStudio/ApertureViews.swift"
s2 = open(p2).read()
s2 = s2.replace(
    "ApplePhotosGraySlider(title: \"Straighten\", value: $store.recipe.straightenAngle, range: -30...30, defaultValue: 0, onInteractive: { store.renderPreview(isInteractive: true) }) { store.renderPreview() }",
    "ApplePhotosGraySlider(title: \"Straighten\", value: $store.recipe.straightenAngle, range: -30...30, defaultValue: 0, onInteractive: { store.renderPreview(isInteractive: true) }) { store.renderPreview() }\n                            Button(action: { store.autoStraightenHorizon() }) { Label(\"Auto-Straighten Horizon (Vision)\", systemImage: \"level\") }.controlSize(.mini).tint(.orange)"
)
open(p2, "w").write(s2)

# 3. Tilføj Add to Album ▸ og Remove from Current Album i højreklik-menuen i ApertureMain.swift
p3 = "/Users/henrik/ApertureStudio/ApertureMain.swift"
s3 = open(p3).read()
album_menu = """Menu {
                            let userCols: [(String, String)] = {
                                var list: [(String, String)] = []
                                let res = PHAssetCollection.fetchAssetCollections(with: .album, subtype: .albumRegular, options: nil)
                                res.enumerateObjects { c, _, _ in list.append((c.localIdentifier, c.localizedTitle ?? "Album")) }
                                return list.sorted { $0.1.localizedStandardCompare($1.1) == .orderedAscending }
                            }()
                            ForEach(userCols, id: \\.0) { colID, colTitle in
                                Button(colTitle) { store.addSelectedAssetsToAlbum(collectionID: colID) }
                            }
                        } label: { Label("Add to Album", systemImage: "folder.badge.plus") }
                        if store.selectedAlbumID != "ALL_PHOTOS" && !store.selectedAlbumID.hasPrefix("SMART_") && !store.selectedAlbumID.hasPrefix("MEDIA_") && !store.selectedAlbumID.hasPrefix("OTHER_") {
                            Button(action: { store.removeSelectedAssetsFromCurrentAlbum() }) { Label("Remove from Current Album", systemImage: "folder.badge.minus") }
                        }
                        Button(action: { store.exportUnmodifiedOriginals() })"""

s3 = s3.replace("Button(action: { store.exportUnmodifiedOriginals() })", album_menu, 1)
open(p3, "w").write(s3)
print("Album-menu, Live Text (OCR) og Auto-Straighten koblet ind!")
