import Foundation
import CoreImage
import AppKit

final class GreycardBridge: @unchecked Sendable {
    static let shared = GreycardBridge()
    private let lock = NSLock()
    private var currentPath: String = ""
    private var session: UnsafeMutableRawPointer? = nil

    private init() {
        let home = FileManager.default.homeDirectoryForCurrentUser.path
        let candidates = ["\(home)/Library/Caches/greycard/lensfun", "/opt/homebrew/share/lensfun", "/usr/local/share/lensfun"]
        if let found = candidates.first(where: { FileManager.default.fileExists(atPath: $0) }) {
            setenv("LENSFUN_DB_PATH", found, 0)
        }
    }

    func render(url: URL, edit: GreycardEdit, longEdge: UInt32, sixteenBit: Bool = false, displayP3: Bool = false) -> CIImage? {
        lock.lock()
        defer { lock.unlock() }
        let path = url.path
        if currentPath != path || session == nil {
            if let old = session { gc_session_free(old); session = nil }
            session = path.withCString { gc_session_open($0, true) }
            currentPath = session != nil ? path : ""
        }
        guard let sess = session else { return nil }
        var out = GcImageOut(width: 0, height: 0, channels: 3, is_16bit: false, ptr: nil, len: 0)
        let ok = edit.toJSON().withCString { gc_render(sess, $0, longEdge, sixteenBit, displayP3, &out) }
        guard ok, let ptr = out.ptr, out.width > 0, out.height > 0 else { return nil }
        defer { gc_buffer_free(ptr, out.len) }

        let w = Int(out.width), h = Int(out.height)
        let bpc = out.is_16bit ? 16 : 8
        let bpr = w * 3 * (out.is_16bit ? 2 : 1)
        let data = Data(bytes: ptr, count: out.len)
        guard let provider = CGDataProvider(data: data as CFData) else { return nil }
        let cs = displayP3
            ? (CGColorSpace(name: CGColorSpace.displayP3) ?? CGColorSpaceCreateDeviceRGB())
            : (CGColorSpace(name: CGColorSpace.sRGB) ?? CGColorSpaceCreateDeviceRGB())
        let info = CGBitmapInfo(rawValue: CGImageAlphaInfo.none.rawValue | (out.is_16bit ? CGImageByteOrderInfo.order16Host.rawValue : 0))
        guard let cg = CGImage(width: w, height: h, bitsPerComponent: bpc, bitsPerPixel: bpc * 3, bytesPerRow: bpr, space: cs, bitmapInfo: info, provider: provider, decode: nil, shouldInterpolate: true, intent: .defaultIntent) else { return nil }
        return CIImage(cgImage: cg)
    }

    func isModelInstalled(_ modelID: String) -> Bool {
        modelID.withCString { gc_model_installed($0) }
    }

    func fetchModel(_ modelID: String) -> Bool {
        modelID.withCString { gc_fetch_model($0) }
    }

    func defaultEditJSON(isRaw: Bool) -> String {
        guard let ptr = gc_default_edit_json(isRaw) else { return "{}" }
        defer { gc_string_free(ptr) }
        return String(cString: ptr)
    }

    func invalidateSession() {
        lock.lock()
        if let old = session { gc_session_free(old); session = nil }
        currentPath = ""
        lock.unlock()
    }
}
