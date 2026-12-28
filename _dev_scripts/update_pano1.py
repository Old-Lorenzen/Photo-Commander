p = "/Users/henrik/ApertureStudio/AperturePanorama.swift"
s = open(p).read()

fmt_enum = """enum PanoramaSaveFormat: String, CaseIterable, Identifiable {
    case jpg = "JPG"
    case tiff = "TIFF"
    case png = "PNG"
    var id: String { rawValue }
}

enum PanoramaDirection"""

s = s.replace("enum PanoramaDirection", fmt_enum, 1)

old_save = """    func saveStitchedPanorama(projection: PanoramaProjection, direction: PanoramaDirection = .auto, autoCrop: Bool, levelExposure: Bool, groupInStack: Bool = true) {
        let sel = panoramaAssets; guard sel.count >= 2 else { return }
        let sourceIDs = sel.map(\\.localIdentifier)
        showPanoramaSheet = false; isStitching = true; statusText = "Rendering \\(projection.rawValue) Panorama..."
        let aid = selectedAlbumID
        Task.detached(priority: .userInitiated) {
            let ctx = CIContext(options: [.useSoftwareRenderer: false])
            guard let ci = LibraryStore.buildPanoramaCI(from: sel, projection: projection, direction: direction, autoCrop: autoCrop, levelExposure: levelExposure, maxDimension: 100000),
                  let cs = CGColorSpace(name: CGColorSpace.sRGB) else { await MainActor.run { self.isStitching = false }; return }
            let url = FileManager.default.temporaryDirectory.appendingPathComponent("Pano_\\(UUID().uuidString).jpg")
            try? ctx.writeJPEGRepresentation(of: ci, to: url, colorSpace: cs, options: [kCGImageDestinationLossyCompressionQuality as CIImageRepresentationOption: 0.99])"""

new_save = """    func saveStitchedPanorama(projection: PanoramaProjection, direction: PanoramaDirection = .auto, autoCrop: Bool, levelExposure: Bool, groupInStack: Bool = true, format: PanoramaSaveFormat = .jpg) {
        let sel = panoramaAssets; guard sel.count >= 2 else { return }
        let sourceIDs = sel.map(\\.localIdentifier)
        showPanoramaSheet = false; isStitching = true; statusText = "Rendering \\(projection.rawValue) Panorama (\\(format.rawValue))..."
        let aid = selectedAlbumID
        Task.detached(priority: .userInitiated) {
            let ctx = CIContext(options: [.useSoftwareRenderer: false])
            guard let ci = LibraryStore.buildPanoramaCI(from: sel, projection: projection, direction: direction, autoCrop: autoCrop, levelExposure: levelExposure, maxDimension: 100000),
                  let cs = CGColorSpace(name: CGColorSpace.sRGB) else { await MainActor.run { self.isStitching = false }; return }
            let ext = format == .tiff ? "tif" : (format == .png ? "png" : "jpg")
            let url = FileManager.default.temporaryDirectory.appendingPathComponent("Pano_\\(UUID().uuidString).\\(ext)")
            switch format {
            case .tiff:
                try? ctx.writeTIFFRepresentation(of: ci, to: url, format: .RGBA16, colorSpace: cs, options: [:])
            case .png:
                try? ctx.writePNGRepresentation(of: ci, to: url, format: .RGBA8, colorSpace: cs, options: [:])
            case .jpg:
                try? ctx.writeJPEGRepresentation(of: ci, to: url, colorSpace: cs, options: [kCGImageDestinationLossyCompressionQuality as CIImageRepresentationOption: 0.99])
            }"""

assert old_save in s, "saveStitchedPanorama ikke fundet"
s = s.replace(old_save, new_save, 1)
open(p, "w").write(s)
print("Del 1 færdig!")
