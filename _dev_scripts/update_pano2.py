p = "/Users/henrik/ApertureStudio/AperturePanorama.swift"
s = open(p).read()

start_idx = s.find("struct PanoramaPreviewSheet: View {")
assert start_idx != -1, "PanoramaPreviewSheet ikke fundet"

new_sheet = """struct PanoramaPreviewSheet: View {
    @ObservedObject var store: LibraryStore
    @State private var projection: PanoramaProjection = .cylindrical
    @State private var direction: PanoramaDirection = .auto
    @State private var autoCrop = true
    @State private var levelExposure = true
    @State private var groupInStack = true
    @State private var saveFormat: PanoramaSaveFormat = .jpg
    @State private var previewImg: NSImage?
    @State private var previewCache: [String: NSImage] = [:]
    @State private var busy = false
    @State private var progress: Double = 0.0
    @State private var progressText: String = "Starting..."
    @State private var isExpandedScreen: Bool = true
    @State private var showLoupe: Bool = false

    private func cacheKey(proj: PanoramaProjection, dir: PanoramaDirection, crop: Bool, level: Bool) -> String {
        let ids = store.panoramaAssets.map(\\.localIdentifier).joined(separator: ",")
        return "\\(ids)|\\(proj.rawValue)|\\(dir.rawValue)|\\(crop)|\\(level)"
    }

    private func centerWindow() {
        DispatchQueue.main.async {
            NSApp.keyWindow?.center()
        }
    }

    var body: some View {
        VStack(spacing: 0) {
            HStack(spacing: 10) {
                Text("Panorama Merge Preview (\\(store.panoramaAssets.count) Frames • \\(Int(previewImg?.size.width ?? 0))×\\(Int(previewImg?.size.height ?? 0)))")
                    .font(.headline)
                Spacer()
                Button(action: { showLoupe.toggle() }) {
                    Label("Loupe", systemImage: "loupe")
                        .font(.caption)
                        .foregroundColor(showLoupe ? .orange : .primary)
                }
                .buttonStyle(.bordered).controlSize(.small)
                .disabled(previewImg == nil)

                Button(action: {
                    isExpandedScreen.toggle()
                    centerWindow()
                }) {
                    Label(isExpandedScreen ? "Half Screen" : "Full Screen", systemImage: isExpandedScreen ? "arrow.down.right.and.arrow.up.left" : "arrow.up.left.and.arrow.down.right")
                        .font(.caption)
                }
                .buttonStyle(.bordered).controlSize(.small)

                Picker("", selection: $saveFormat) {
                    ForEach(PanoramaSaveFormat.allCases) { f in
                        Text(f.rawValue).tag(f)
                    }
                }
                .labelsHidden()
                .pickerStyle(.segmented)
                .frame(width: 145)
                .controlSize(.small)

                Button("Cancel") { store.showPanoramaSheet = false }
                Button("Merge & Save (\\(saveFormat.rawValue))") {
                    store.saveStitchedPanorama(
                        projection: projection,
                        direction: direction,
                        autoCrop: autoCrop,
                        levelExposure: levelExposure,
                        groupInStack: groupInStack,
                        format: saveFormat
                    )
                }
                .buttonStyle(.borderedProminent)
                .tint(.orange)
                .disabled(busy || previewImg == nil)
            }
            .padding(14)
            .background(Color(white: 0.14))

            HStack(spacing: 0) {
                ZStack {
                    Color(white: 0.09)
                    if busy {
                        VStack(spacing: 10) {
                            HStack {
                                ProgressView().controlSize(.small)
                                Text(progressText).font(.subheadline.monospacedDigit()).foregroundColor(.white)
                                Spacer()
                                Text("\\(Int((progress * 100).rounded()))%").font(.subheadline.bold().monospacedDigit()).foregroundColor(.orange)
                            }
                            ProgressView(value: progress, total: 1.0).progressViewStyle(.linear).tint(.orange)
                        }
                        .padding(20).frame(width: 360)
                        .background(.ultraThinMaterial, in: RoundedRectangle(cornerRadius: 12))
                        .overlay(RoundedRectangle(cornerRadius: 12).stroke(Color.orange.opacity(0.6), lineWidth: 1))
                    } else if let img = previewImg {
                        Image(nsImage: img).resizable().scaledToFit().padding(16)
                            .overlay {
                                if showLoupe {
                                    ApertureLoupeOverlay(image: img, isPresented: $showLoupe)
                                }
                            }
                    } else {
                        Text("Could not decode selected frames — check console or try fewer frames").foregroundColor(.orange)
                    }
                }
                .frame(maxWidth: .infinity, maxHeight: .infinity)

                VStack(alignment: .leading, spacing: 12) {
                    Text("PROJECTION").font(.caption2.bold()).foregroundColor(.orange)
                    ForEach(PanoramaProjection.allCases) { m in
                        let isCached = previewCache[cacheKey(proj: m, dir: direction, crop: autoCrop, level: levelExposure)] != nil
                        Button(action: { projection = m }) {
                            VStack(alignment: .leading, spacing: 2) {
                                HStack {
                                    Text(m.rawValue).font(.subheadline.bold()).foregroundColor(projection == m ? .orange : .white)
                                    Spacer()
                                    if isCached {
                                        Text("Cached")
                                            .font(.system(size: 9, weight: .semibold))
                                            .foregroundColor(.green)
                                            .padding(.horizontal, 5).padding(.vertical, 1)
                                            .background(Color.green.opacity(0.18), in: Capsule())
                                    }
                                }
                                Text(m.subtitle).font(.caption2).foregroundColor(.secondary)
                            }
                            .padding(8)
                            .frame(maxWidth: .infinity, alignment: .leading)
                            .background(RoundedRectangle(cornerRadius: 8).fill(projection == m ? Color.orange.opacity(0.18) : Color(white: 0.18)))
                        }
                        .buttonStyle(.plain)
                    }
                    Divider()
                    Text("PAN DIRECTION").font(.caption2.bold()).foregroundColor(.orange)
                    Picker("", selection: $direction) {
                        ForEach(PanoramaDirection.allCases) { d in Text(d.rawValue).tag(d) }
                    }
                    .labelsHidden()
                    .pickerStyle(.segmented)
                    .controlSize(.small)
                    Divider()
                    Toggle("Auto Crop Edges", isOn: $autoCrop).font(.caption)
                    Toggle("Level Exposure", isOn: $levelExposure).font(.caption)
                    Toggle("Group with Source Photos", isOn: $groupInStack).font(.caption)
                    Spacer()
                }
                .padding(14)
                .frame(width: 295)
                .background(Color(white: 0.13))
            }
        }
        .frame(
            width: (NSScreen.main?.visibleFrame.width ?? 1440) * (isExpandedScreen ? 0.94 : 0.58),
            height: (NSScreen.main?.visibleFrame.height ?? 900) * (isExpandedScreen ? 0.92 : 0.68)
        )
        .onAppear {
            centerWindow()
            run()
        }
        .onChange(of: projection) { run() }
        .onChange(of: direction) { run() }
        .onChange(of: autoCrop) { run() }
        .onChange(of: levelExposure) { run() }
    }

    func run() {
        let key = cacheKey(proj: projection, dir: direction, crop: autoCrop, level: levelExposure)
        if let hit = previewCache[key] {
            previewImg = hit
            busy = false
            return
        }
        let a = store.panoramaAssets
        let p = projection, d = direction, c = autoCrop, l = levelExposure
        busy = true
        progress = 0.02
        progressText = "Preparing \\(a.count) frames..."
        Task.detached(priority: .userInitiated) {
            let ctx = CIContext(options: [.useSoftwareRenderer: false])
            let out: NSImage?
            if let ci = LibraryStore.buildPanoramaCI(from: a, projection: p, direction: d, autoCrop: c, levelExposure: l, maxDimension: 2000, onProgress: { frac, msg in
                Task { @MainActor in progress = frac; progressText = msg }
            }), let cg = ctx.createCGImage(ci, from: ci.extent) {
                out = NSImage(cgImage: cg, size: NSSize(width: cg.width, height: cg.height))
            } else {
                out = nil
            }
            await MainActor.run {
                if let out { previewCache[key] = out }
                previewImg = out
                busy = false
            }
        }
    }
}
"""

s = s[:start_idx] + new_sheet
open(p, "w").write(s)
print("Del 2 færdig!")
