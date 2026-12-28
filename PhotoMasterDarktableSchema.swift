import Foundation
import SwiftUI

/// Field layout derived directly from darktable 5.8.0's `dt_iop_<module>_params_t` C structs.
/// `offset` and `totalBytes` match `sizeof` / `offsetof` on arm64 so XMP `darktable:params`
/// blobs are byte-for-byte compatible with darktable's C pixelpipe.
struct DTIOPFieldSpec: Codable, Identifiable {
    let name: String
    let ctype: String
    let kind: String
    let offset: Int
    let size: Int
    let count: Int
    let totalBytes: Int
    let min: Double
    let max: Double
    let `default`: Double
    let label: String
    let hasRange: Bool
    var id: String { name }
}

struct DTIOPModuleSpec: Codable, Identifiable {
    let id: String
    let version: Int
    let struct_size: Int
    let fields: [DTIOPFieldSpec]
    var name: String { id.replacingOccurrences(of: "_", with: " ").capitalized }
}

@MainActor
final class DarktableSchemaStore: ObservableObject {
    static let shared = DarktableSchemaStore()
    @Published var modules: [DTIOPModuleSpec] = []
    @Published var values: [String: Double] = [:]

    var moduleMap: [String: DTIOPModuleSpec] {
        Dictionary(uniqueKeysWithValues: modules.map { ($0.id, $0) })
    }

    init() {
        let paths = [
            Bundle.main.resourceURL?.appendingPathComponent("dt_iop_schema.json").path ?? "",
            "/Volumes/Master Foto Drive/Photo Commander/dt_iop_schema.json"
        ]
        for p in paths where FileManager.default.fileExists(atPath: p) {
            if let data = try? Data(contentsOf: URL(fileURLWithPath: p)),
               let decoded = try? JSONDecoder().decode([DTIOPModuleSpec].self, from: data),
               !decoded.isEmpty {
                self.modules = decoded
                for m in decoded {
                    for f in m.fields {
                        self.values["\(m.id).\(f.name)"] = f.default
                    }
                }
                break
            }
        }
    }

    func spec(for module: String) -> DTIOPModuleSpec? {
        modules.first { $0.id == module }
    }

    func value(mod: String, field: String, fallback: Double) -> Double {
        values["\(mod).\(field)"] ?? fallback
    }

    func setValue(mod: String, field: String, _ val: Double) {
        values["\(mod).\(field)"] = val
    }

    /// Produces the exact little-endian C struct bytes for darktable:params.
    func hexParams(for spec: DTIOPModuleSpec) -> String {
        var bytes = [UInt8](repeating: 0, count: max(0, spec.struct_size))
        for f in spec.fields {
            let v = values["\(spec.id).\(f.name)"] ?? f.default
            let elemSize = f.size
            for i in 0..<max(1, f.count) {
                let pos = f.offset + i * elemSize
                guard pos >= 0, pos + elemSize <= bytes.count else { continue }
                func writeBytes<T>(_ value: T) {
                    var v = value
                    withUnsafeBytes(of: &v) { raw in
                        bytes.replaceSubrange(pos..<pos + elemSize, with: raw.bindMemory(to: UInt8.self))
                    }
                }
                switch (f.kind, elemSize) {
                case ("float", 4): writeBytes(Float(v).bitPattern.littleEndian)
                case ("double", 8): writeBytes(v.bitPattern.littleEndian)
                case ("char", 1), ("int", 1): bytes[pos] = UInt8(truncatingIfNeeded: Int(v.rounded()))
                case ("int", 2): writeBytes(Int16(v.rounded()).littleEndian)
                case ("int", 4): writeBytes(Int32(v.rounded()).littleEndian)
                case ("int", 8): writeBytes(Int64(v.rounded()).littleEndian)
                default: break
                }
            }
        }
        return bytes.map { String(format: "%02x", $0) }.joined()
    }
}
