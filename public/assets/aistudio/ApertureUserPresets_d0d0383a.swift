import SwiftUI
import CoreImage

struct ApertureCustomPreset: Codable, Identifiable, Equatable {
    var id: UUID = UUID()
    var name: String
    var createdAt: Date = Date()
    var recipe: EditRecipe
}

@MainActor
final class ApertureUserPresetsStore: ObservableObject {
    static let shared = ApertureUserPresetsStore()
    @Published var presets: [ApertureCustomPreset] = []
    @Published var thumbnails: [UUID: NSImage] = [:]
    private let fileURL: URL = {
        let d = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask).first!.appendingPathComponent("PhotoCommander", isDirectory: true)
        try? FileManager.default.createDirectory(at: d, withIntermediateDirectories: true)
        return d.appendingPathComponent("user_presets.json")
    }()
    init() { load() }
    func load() {
        guard let data = try? Data(contentsOf: fileURL),
              let decoded = try? JSONDecoder().decode([ApertureCustomPreset].self, from: data) else { return }
        presets = decoded
    }
    func saveToDisk() {
        if let data = try? JSONEncoder().encode(presets) { try? data.write(to: fileURL, options: .atomic) }
    }
    func addPreset(name: String, recipe: EditRecipe, previewCI: CIImage?, context: CIContext) {
        var clean = recipe; clean.keywords = []; clean.rating = 0; clean.isRejected = false
        let item = ApertureCustomPreset(name: name, recipe: clean)
        presets.insert(item, at: 0)
        saveToDisk()
        if let src = previewCI { renderThumbnail(for: item, source: src, context: context) }
    }
    func deletePreset(_ id: UUID) {
        presets.removeAll { $0.id == id }; thumbnails.removeValue(forKey: id); saveToDisk()
    }
    func renderThumbnail(for preset: ApertureCustomPreset, source: CIImage, context: CIContext) {
        let scale = min(1.0, 96.0 / max(1.0, max(source.extent.width, source.extent.height)))
        let small = source.transformed(by: CGAffineTransform(scaleX: scale, y: scale))
        if let cg = context.createCGImage(small, from: small.extent) {
            thumbnails[preset.id] = NSImage(cgImage: cg, size: NSSize(width: cg.width, height: cg.height))
        }
    }
}
