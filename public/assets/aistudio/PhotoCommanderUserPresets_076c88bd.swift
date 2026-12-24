import SwiftUI
import CoreImage

struct PhotoCommanderCustomPreset: Codable, Identifiable, Equatable {
    var id: UUID = UUID()
    var name: String
    var createdAt: Date = Date()
    var recipe: EditRecipe
}

@MainActor
final class PhotoCommanderUserPresetsStore: ObservableObject {
    static let shared = PhotoCommanderUserPresetsStore()
    @Published var presets: [PhotoCommanderCustomPreset] = []
    @Published var thumbnails: [UUID: NSImage] = [:]
    private let fileURL: URL = {
        let d = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask).first!.appendingPathComponent("PhotoCommander", isDirectory: true)
        try? FileManager.default.createDirectory(at: d, withIntermediateDirectories: true)
        return d.appendingPathComponent("user_presets.json")
    }()
    init() { load() }
    func load() {
        guard let data = try? Data(contentsOf: fileURL),
              let decoded = try? JSONDecoder().decode([PhotoCommanderCustomPreset].self, from: data) else { return }
        presets = decoded
    }
    func saveToDisk() {
        if let data = try? JSONEncoder().encode(presets) { try? data.write(to: fileURL, options: .atomic) }
    }
    func addPreset(name: String, recipe: EditRecipe, previewCI: CIImage?, context: CIContext) {
        var clean = recipe; clean.keywords = []; clean.rating = 0; clean.isRejected = false
        let item = PhotoCommanderCustomPreset(name: name, recipe: clean)
        presets.insert(item, at: 0)
        saveToDisk()
        if let src = previewCI { renderThumbnail(for: item, source: src, context: context) }
    }
    func deletePreset(_ id: UUID) {
        presets.removeAll { $0.id == id }; thumbnails.removeValue(forKey: id); saveToDisk()
    }
    func renderThumbnail(for preset: PhotoCommanderCustomPreset, source: CIImage, context: CIContext) {
        let scale = min(1.0, 96.0 / max(1.0, max(source.extent.width, source.extent.height)))
        let small = source.transformed(by: CGAffineTransform(scaleX: scale, y: scale))
        if let cg = context.createCGImage(small, from: small.extent) {
            thumbnails[preset.id] = NSImage(cgImage: cg, size: NSSize(width: cg.width, height: cg.height))
        }
    }
}
