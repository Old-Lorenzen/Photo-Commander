# 1. Tilføj Hide, Revert, Export Original + Live Photo Key Frame slider i AperturePhotoKitTools.swift
p1 = "/Users/henrik/ApertureStudio/AperturePhotoKitTools.swift"
s1 = open(p1).read()

s1 = s1.replace(
    "@State private var showLivePhotoSheet: Bool = false",
    "@State private var showLivePhotoSheet: Bool = false\n    @State private var liveKeyPos: Double = 0.5"
)

old_btns = """                    Button(role: .destructive, action: { store.deleteSelectedInApplePhotos() }) {
                        Label("Delete in Photos", systemImage: "trash")
                            .font(.caption)
                    }
                    .buttonStyle(.bordered).controlSize(.small)
                }"""

new_btns = """                    Button(role: .destructive, action: { store.deleteSelectedInApplePhotos() }) {
                        Label("Delete in Photos", systemImage: "trash")
                            .font(.caption)
                    }
                    .buttonStyle(.bordered).controlSize(.small)
                }

                HStack(spacing: 6) {
                    Button(action: { store.toggleHiddenInApplePhotos() }) {
                        Label(asset.isHidden ? "Unhide" : "Hide", systemImage: asset.isHidden ? "eye" : "eye.slash")
                            .font(.caption)
                    }
                    .buttonStyle(.bordered).controlSize(.small)

                    Button(action: { store.revertSelectedToOriginalInApplePhotos() }) {
                        Label("Revert Original", systemImage: "arrow.uturn.backward.circle")
                            .font(.caption)
                    }
                    .buttonStyle(.bordered).controlSize(.small)

                    Button(action: { store.exportUnmodifiedOriginals() }) {
                        Label("Export Original", systemImage: "square.and.arrow.up.on.square")
                            .font(.caption)
                    }
                    .buttonStyle(.bordered).controlSize(.small)
                }"""

assert old_btns in s1, "Kunne ikke finde Delete in Photos knap"
s1 = s1.replace(old_btns, new_btns, 1)

old_live_sheet = """                    LivePhotoPlayerView(asset: a)
                        .frame(width: 680, height: 480)
                        .background(Color.black)
                        .cornerRadius(8)"""

new_live_sheet = """                    LivePhotoPlayerView(asset: a)
                        .frame(width: 680, height: 480)
                        .background(Color.black)
                        .cornerRadius(8)
                    HStack(spacing: 10) {
                        Text("Key Frame:").font(.caption)
                        Slider(value: $liveKeyPos, in: 0.0...1.0).frame(width: 240).tint(.orange)
                        Button("Update Live Photo") {
                            store.updateLivePhotoKeyFrame(normalizedTime: liveKeyPos)
                            showLivePhotoSheet = false
                        }
                        .buttonStyle(.borderedProminent).tint(.orange).controlSize(.small)
                    }"""

assert old_live_sheet in s1, "Kunne ikke finde LivePhotoPlayerView"
s1 = s1.replace(old_live_sheet, new_live_sheet, 1)
open(p1, "w").write(s1)

# 2. Tilføj Export Originals, Hide og Revert til højreklik-menuen i ApertureMain.swift
p2 = "/Users/henrik/ApertureStudio/ApertureMain.swift"
s2 = open(p2).read()

s2 = s2.replace(
    "Button(\"Delete in Apple Photos...\", role: .destructive) { store.deleteSelectedInApplePhotos() }",
    """Button(action: { store.exportUnmodifiedOriginals() }) { Label("Export Unmodified Originals...", systemImage: "square.and.arrow.up.on.square") }
                        Button(action: { store.toggleHiddenInApplePhotos() }) { Label("Hide / Unhide in Apple Photos", systemImage: "eye.slash") }
                        Button(action: { store.revertSelectedToOriginalInApplePhotos() }) { Label("Revert to Original in Apple Photos", systemImage: "arrow.uturn.backward.circle") }
                        Button("Delete in Apple Photos...", role: .destructive) { store.deleteSelectedInApplePhotos() }"""
)
open(p2, "w").write(s2)
print("Alle 5 ekstra PhotoKit-funktioner koblet ind i UI!")
