# 1. ApertureModels.swift: tilføj portraitBokehAmount
pm = "/Users/henrik/ApertureStudio/ApertureModels.swift"
sm = open(pm).read()
if "portraitBokehAmount" not in sm:
    sm = sm.replace(
        "    var videoFlipV: Bool = false\n}",
        "    var videoFlipV: Bool = false\n    var portraitBokehAmount: Double = 0.0\n}"
    )
    open(pm, "w").write(sm)

# 2. ApertureEngine.swift: tilføj liveObserver + portraitDisparityCI + CIDepthBlurEffect
pe = "/Users/henrik/ApertureStudio/ApertureEngine.swift"
se = open(pe).read()
if "liveObserver" not in se:
    se = se.replace(
        "@Published var focusStackAssets: [PHAsset] = []\n",
        "@Published var focusStackAssets: [PHAsset] = []\n    @Published var hasPortraitDepth: Bool = false\n    var portraitDisparityCI: CIImage? = nil\n    private var liveObserver: LivePhotoLibraryObserver? = nil\n"
    )
    se = se.replace(
        "loadAssets()",
        "if liveObserver == nil { liveObserver = LivePhotoLibraryObserver(store: self) }\n        loadAssets()",
        1
    )
    se = se.replace(
        "let effURL = self.rawForgeOverrides[asset.localIdentifier] ?? url",
        """let effURL = self.rawForgeOverrides[asset.localIdentifier] ?? url
                if let disp = self.extractPortraitDisparity(from: url) {
                    self.portraitDisparityCI = disp
                    self.hasPortraitDepth = true
                } else {
                    self.portraitDisparityCI = nil
                    self.hasPortraitDepth = false
                }""",
        1
    )
    open(pe, "w").write(se)

# 3. ApertureViews.swift: tilføj PhotoKitMetadataToolsSection i MetadataInspectorView + Portrait Bokeh slider i AdjustmentsInspectorView
pv = "/Users/henrik/ApertureStudio/ApertureViews.swift"
sv = open(pv).read()
if "PhotoKitMetadataToolsSection" not in sv:
    sv = sv.replace(
        "struct MetadataInspectorView: View {",
        "struct MetadataInspectorView: View {"
    )
    sv = sv.replace(
        "Text(\"EXIF & CAMERA\")",
        "PhotoKitMetadataToolsSection(store: store)\n                Divider()\n                Text(\"EXIF & CAMERA\")",
        1
    )
if "Portrait Depth Bokeh" not in sv:
    sv = sv.replace(
        "if store.isCurrentAssetVideo {",
        """if store.hasPortraitDepth {
                    VStack(alignment: .leading, spacing: 6) {
                        Text("PORTRAIT DEPTH (iPHONE)").font(.caption2.bold()).foregroundColor(.orange)
                        ApplePhotosGraySlider(title: "Aperture Bokeh", value: $store.recipe.portraitBokehAmount, range: 0.0...1.0, defaultValue: 0.0, format: "%.2f") {
                            store.renderPreview()
                        }
                    }
                    .padding(8).background(Color.white.opacity(0.04), in: RoundedRectangle(cornerRadius: 8))
                }
                if store.isCurrentAssetVideo {""",
        1
    )
open(pv, "w").write(sv)

# 4. ApertureMain.swift: tilføj Delete in Apple Photos i højreklik-menuen
pa = "/Users/henrik/ApertureStudio/ApertureMain.swift"
sa = open(pa).read()
if "Delete in Apple Photos..." not in sa:
    sa = sa.replace(
        "Button(\"Focus Stack (\\(store.selectedAssetIDs.count) Photos)...\") { store.openFocusStackPreview() }",
        "Button(\"Focus Stack (\\(store.selectedAssetIDs.count) Photos)...\") { store.openFocusStackPreview() }\n                        Divider()\n                        Button(\"Delete in Apple Photos...\", role: .destructive) { store.deleteSelectedInApplePhotos() }"
    )
    open(pa, "w").write(sa)

# 5. build.sh: tilføj AperturePhotoKitTools.swift
pb = "/Users/henrik/ApertureStudio/build.sh"
sb = open(pb).read()
if "AperturePhotoKitTools.swift" not in sb:
    sb = sb.replace("ApertureFocusStack.swift ", "ApertureFocusStack.swift AperturePhotoKitTools.swift ")
    open(pb, "w").write(sb)

print("Alle 5 PhotoKit-funktioner er koblet ind!")
