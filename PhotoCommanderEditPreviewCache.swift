import Foundation
import AppKit
import CoreImage

enum EditPreviewCache {
    static let dir: URL = {
        let d = FileManager.default.urls(for: .cachesDirectory, in: .userDomainMask).first!
            .appendingPathComponent("PhotoCommander/EditPreviews", isDirectory: true)
        try? FileManager.default.createDirectory(at: d, withIntermediateDirectories: true)
        return d
    }()

    static func fileURL(for assetID: String) -> URL {
        let safe = assetID.replacingOccurrences(of: "/", with: "_")
        return dir.appendingPathComponent("\(safe)_2200.jpg")
    }

    static func exists(for assetID: String) -> Bool {
        FileManager.default.fileExists(atPath: fileURL(for: assetID).path)
    }

    static func loadImage(for assetID: String) -> NSImage? {
        NSImage(contentsOf: fileURL(for: assetID))
    }

    static func delete(for assetID: String) {
        try? FileManager.default.removeItem(at: fileURL(for: assetID))
    }

    static func clearAll() {
        let fm = FileManager.default
        guard let files = try? fm.contentsOfDirectory(at: dir, includingPropertiesForKeys: nil) else { return }
        for f in files where f.pathExtension == "jpg" {
            try? fm.removeItem(at: f)
        }
    }
}

final class ManagedAtomicCounter: @unchecked Sendable {
    private let lock = NSLock()
    private var value = 0
    func increment() -> Int {
        lock.lock(); defer { lock.unlock() }
        value += 1
        return value
    }
}
