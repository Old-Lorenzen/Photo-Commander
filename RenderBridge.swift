import Foundation
import CoreImage
import AppKit

final class RenderBridge: @unchecked Sendable {
    static let shared = RenderBridge()
    private let lock = NSLock()
    private let autoLock = NSLock()
    private let overlayContext = CIContext(options: [.useSoftwareRenderer: false])
    private var currentPath: String = ""
    private var session: UnsafeMutableRawPointer? = nil
    deinit { lock.lock(); if let old = session { gc_session_free(old); session = nil }; lock.unlock() }
    private var autoEVCache: [String: (ev: Double, checkedAt: CFTimeInterval)] = [:]
    private var autoEVSettingSeen: String = ""
    private var fileMetaCache: [String: (size: Int, mtime: Int, checkedAt: CFTimeInterval)] = [:]
    private var renderCache: [String: CIImage] = [:]
    private var renderCacheOrder: [String] = []
    private final class ReleaseToken {
        private let onRelease: () -> Void
        init(_ onRelease: @escaping () -> Void) { self.onRelease = onRelease }
        deinit { onRelease() }
    }

    static let rawExtensions: Set<String> = [
        "nef", "arw", "cr2", "cr3", "raf", "dng", "orf", "rw2", "pef", "srw",
        "3fr", "iiq", "mrw", "x3f", "erf", "mef", "mos", "nrw", "raw", "rwl",
        "ari", "cap", "dcs", "drf", "eip", "k25", "kdc", "mdc", "obm", "ptx",
        "r3d", "srf", "sr2", "sti"
    ]
    /// ON1 / Apple Photos-style highlight metering target (sRGB luminance 99th percentile).
    private static let targetHighlightP99: Double = 180.0
    private static let evPerLumaLevel: Double = 0.0245

    static var autoRAWExposureEnabled: Bool {
        UserDefaults.standard.object(forKey: "pcAutoRAWExposure") as? Bool ?? true
    }
    static var autoRAWExposureOffset: Double {
        UserDefaults.standard.object(forKey: "pcAutoRAWExposureOffset") as? Double ?? -0.25
    }

    /// Retire old cached previews/thumbnails once after a RAW rendering change.
    static func invalidateRenderCachesIfNeeded() {
        let key = "pcRenderCacheVersion"
        if UserDefaults.standard.integer(forKey: key) < 4 {
            RenderBridge.shared.invalidateAutoExposureCache(); UserDefaults.standard.set(4, forKey: key)
        }
    }

    func invalidateAutoExposureCache() {
        autoLock.lock()
        autoEVCache.removeAll()
        fileMetaCache.removeAll()
        autoEVSettingSeen = ""
        autoLock.unlock()
    }

    private init() {
        let home = FileManager.default.homeDirectoryForCurrentUser.path
        let candidates = ["\(home)/Library/Caches/rendercore/lensfun", "/opt/homebrew/share/lensfun", "/usr/local/share/lensfun"]
        if let found = candidates.first(where: { FileManager.default.fileExists(atPath: $0) }) {
            setenv("LENSFUN_DB_PATH", found, 0)
        }
    }

    /// Cached as-shot auto exposure for an unedited RAW, so bright scenes are not blown out
    /// and dark scenes are lifted the way ON1 / Apple Photos renders them. Returns 0 for
    /// non-RAW files or when disabled in Settings.
    private func fileSignature(for path: String) -> (size: Int, mtime: Int) {
        let now = CFAbsoluteTimeGetCurrent()
        autoLock.lock()
        if let c = fileMetaCache[path], (now - c.checkedAt) < 5.0 { autoLock.unlock(); return (c.size, c.mtime) }
        autoLock.unlock()
        let attrs = try? FileManager.default.attributesOfItem(atPath: path)
        let sz = (attrs?[.size] as? NSNumber)?.intValue ?? 0
        let mt = Int((attrs?[.modificationDate] as? Date)?.timeIntervalSince1970 ?? 0)
        autoLock.lock()
        if fileMetaCache.count > 256 { fileMetaCache.removeAll(keepingCapacity: true) }
        fileMetaCache[path] = (sz, mt, now)
        autoLock.unlock()
        return (sz, mt)
    }

    private func logAutoEVDebug(_ line: @autoclosure () -> String) {
        guard UserDefaults.standard.bool(forKey: "pcDebugAutoEV"), let d = line().data(using: .utf8) else { return }
        if let fh = FileHandle(forWritingAtPath: "/tmp/pc_autoev_debug.log") { fh.seekToEndOfFile(); try? fh.write(contentsOf: d); fh.closeFile() }
        else { try? d.write(to: URL(fileURLWithPath: "/tmp/pc_autoev_debug.log"), options: .atomic) }
    }

    func autoExposureEV(for url: URL) -> Double {
        let enabled = Self.autoRAWExposureEnabled, offset = Self.autoRAWExposureOffset
        guard enabled, Self.rawExtensions.contains(url.pathExtension.lowercased()) else { return 0 }
        let fs = fileSignature(for: url.path)
        let key = "\(url.path)|\(fs.size)|\(fs.mtime)"
        autoLock.lock()
        if let c = autoEVCache[key] { autoLock.unlock(); return c.ev }
        autoLock.unlock()
        lock.lock(); defer { lock.unlock() }
        let path = url.path
        if currentPath != path || session == nil {
            if let old = session { gc_session_free(old); session = nil }
            session = path.withCString { gc_session_open($0, true) }
            currentPath = session != nil ? path : ""
        }
        guard let sess = session else { return offset }
        return autoExposureEVLocked(url: url, session: sess, edit: RenderEdit())
    }

    private func autoExposureEVLocked(url: URL, session sess: UnsafeMutableRawPointer, edit: RenderEdit) -> Double {
        let enabled = Self.autoRAWExposureEnabled, offset = Self.autoRAWExposureOffset
        let sigSetting = "\(enabled)|\(offset)", now = CFAbsoluteTimeGetCurrent()
        autoLock.lock()
        if autoEVSettingSeen != sigSetting { autoEVSettingSeen = sigSetting; autoEVCache.removeAll(keepingCapacity: true) }
        autoLock.unlock()
        guard enabled, Self.rawExtensions.contains(url.pathExtension.lowercased()) else { return 0 }
        let fs = fileSignature(for: url.path)
        let key = "\(url.path)|\(fs.size)|\(fs.mtime)"
        autoLock.lock()
        if let c = autoEVCache[key] { autoLock.unlock(); return c.ev }
        autoLock.unlock()
        var ev = 0.0, p0 = 0.0
        if var p99 = smallRenderLuminanceP99Locked(session: sess, edit: edit, exposure: 0) {
            p0 = p99
            ev = max(-2.5, min(2.0, (Self.targetHighlightP99 - p99) * Self.evPerLumaLevel))
            if abs(ev) > 0.15, let r = smallRenderLuminanceP99Locked(session: sess, edit: edit, exposure: ev) {
                ev = max(-2.5, min(2.0, ev + max(-0.6, min(0.6, (Self.targetHighlightP99 - r) * Self.evPerLumaLevel))))
            }
        }
        ev += offset
        logAutoEVDebug("[autoEV] \(url.lastPathComponent) p99=\(Int(p0)) ev=\(String(format: "%.2f", ev))\n")
        autoLock.lock()
        if autoEVCache.count > 200 { autoEVCache.removeAll(keepingCapacity: true) }
        autoEVCache[key] = (ev, now)
        autoLock.unlock()
        return ev
    }

    private func smallRenderLuminanceP99Locked(session sess: UnsafeMutableRawPointer, edit: RenderEdit, exposure: Double) -> Double? {
        var probe = edit; probe.noise = RenderEdit.GcNoise(); probe.light.exposure = exposure; probe.light.enabled = true
        var out = GcImageOut(width: 0, height: 0, channels: 3, is_16bit: false, ptr: nil, len: 0)
        let ok = probe.toJSONData().withUnsafeBytes { raw -> Bool in
            guard let base = raw.bindMemory(to: CChar.self).baseAddress else { return false }
            return gc_render(sess, base, 320, false, false, &out)
        }
        guard ok, let ptr = out.ptr, out.width > 0, out.height > 0 else { return nil }
        defer { gc_buffer_free(ptr, out.len) }
        let count = Int(out.width) * Int(out.height)
        guard out.len >= count * 3 else { return nil }
        let buf = UnsafeBufferPointer(start: ptr, count: count * 3)
        var hist = [Int](repeating: 0, count: 256)
        for i in 0..<count { let k = i * 3; hist[(77 * Int(buf[k]) + 150 * Int(buf[k+1]) + 29 * Int(buf[k+2])) >> 8] += 1 }
        let rank = max(1, Int(Double(count) * 0.99)); var acc = 0
        for v in 0..<256 { acc += hist[v]; if acc >= rank { return Double(v) } }
        return 255.0
    }

    func render(url: URL, edit: RenderEdit, longEdge: UInt32, sixteenBit: Bool = false, displayP3: Bool = false, applyAutoEV: Bool = true) -> CIImage? {
        let path = url.path
        let fs = fileSignature(for: path)
        let rKey = "\(path)|\(fs.size)|\(fs.mtime)|\(longEdge)|\(sixteenBit)|\(displayP3)|\(applyAutoEV)|\(edit.toJSONData().hashValue)"
        lock.lock()
        if let hit = renderCache[rKey] {
            lock.unlock()
            return hit
        }
        defer { lock.unlock() }
        if currentPath != path || session == nil {
            if let old = session { gc_session_free(old); session = nil }
            session = path.withCString { gc_session_open($0, true) }
            currentPath = session != nil ? path : ""
        }
        guard let sess = session else { return nil }
        let autoEV = applyAutoEV ? autoExposureEVLocked(url: url, session: sess, edit: edit) : 0.0
        var finalEdit = edit
        if autoEV != 0 { finalEdit.light.exposure += autoEV; finalEdit.light.enabled = true }
        var out = GcImageOut(width: 0, height: 0, channels: 3, is_16bit: false, ptr: nil, len: 0)
        let ok = finalEdit.toJSONData().withUnsafeBytes { raw -> Bool in
            guard let base = raw.bindMemory(to: CChar.self).baseAddress else { return false }
            return gc_render(sess, base, longEdge, sixteenBit, displayP3, &out)
        }
        guard ok, let ptr = out.ptr, out.width > 0, out.height > 0 else { return nil }
        let w = Int(out.width), h = Int(out.height)
        let bpc = out.is_16bit ? 16 : 8, bpr = w * 3 * (out.is_16bit ? 2 : 1)
        let n = out.len
        let ret = Unmanaged.passRetained(ReleaseToken { gc_buffer_free(ptr, n) }).toOpaque()
        guard let provider = CGDataProvider(dataInfo: ret, data: UnsafeRawPointer(ptr), size: Int(n), releaseData: { i, _, _ in
            if let i { Unmanaged<ReleaseToken>.fromOpaque(i).release() }
        }) else { Unmanaged<ReleaseToken>.fromOpaque(ret).release(); return nil }
        let cs = displayP3
            ? (CGColorSpace(name: CGColorSpace.displayP3) ?? CGColorSpaceCreateDeviceRGB())
            : (CGColorSpace(name: CGColorSpace.sRGB) ?? CGColorSpaceCreateDeviceRGB())
        let info = CGBitmapInfo(rawValue: CGImageAlphaInfo.none.rawValue | (out.is_16bit ? CGImageByteOrderInfo.order16Host.rawValue : 0))
        guard let cg = CGImage(width: w, height: h, bitsPerComponent: bpc, bitsPerPixel: bpc * 3, bytesPerRow: bpr, space: cs, bitmapInfo: info, provider: provider, decode: nil, shouldInterpolate: true, intent: .defaultIntent) else { return nil }
        let outCI = CIImage(cgImage: cg)
        if renderCache[rKey] == nil { renderCacheOrder.append(rKey) }
        renderCache[rKey] = outCI
        while renderCacheOrder.count > 8 {
            let oldK = renderCacheOrder.removeFirst()
            renderCache.removeValue(forKey: oldK)
        }
        return outCI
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

    func renderObjectMaskOverlay(url: URL, edit: RenderEdit, maskID: UInt64, longEdge: UInt32 = 420) -> NSImage? {
        guard let targetAdj = edit.adjustments.first(where: { $0.id == maskID }) else { return nil }
        var baseEdit = RenderEdit()
        baseEdit.geometry = edit.geometry
        var hiEdit = baseEdit
        var maskAdj = targetAdj
        maskAdj.enabled = true
        maskAdj.opacity = 1.0
        maskAdj.look = RenderEdit.GcLook()
        maskAdj.look.light.enabled = true
        maskAdj.look.light.exposure = 3.5
        hiEdit.adjustments = [maskAdj]

        guard let baseCI = render(url: url, edit: baseEdit, longEdge: longEdge, sixteenBit: false, displayP3: false),
              let hiCI = render(url: url, edit: hiEdit, longEdge: longEdge, sixteenBit: false, displayP3: false) else { return nil }
        let ext = baseCI.extent
        let w = Int(ext.width), h = Int(ext.height)
        guard w > 8, h > 8 else { return nil }
        let ctx = overlayContext
        guard let baseCG = ctx.createCGImage(baseCI, from: ext),
              let hiCG = ctx.createCGImage(hiCI, from: ext) else { return nil }

        let count = w * h
        let cs = CGColorSpaceCreateDeviceRGB()
        let info = CGImageAlphaInfo.premultipliedLast.rawValue
        var baseBuf = [UInt8](repeating: 0, count: count * 4)
        var hiBuf = [UInt8](repeating: 0, count: count * 4)
        var outBuf = [UInt8](repeating: 0, count: count * 4)
        guard let bCtx = CGContext(data: &baseBuf, width: w, height: h, bitsPerComponent: 8, bytesPerRow: w * 4, space: cs, bitmapInfo: info),
              let hCtx = CGContext(data: &hiBuf, width: w, height: h, bitsPerComponent: 8, bytesPerRow: w * 4, space: cs, bitmapInfo: info) else { return nil }
        bCtx.draw(baseCG, in: CGRect(x: 0, y: 0, width: w, height: h))
        hCtx.draw(hiCG, in: CGRect(x: 0, y: 0, width: w, height: h))

        baseBuf.withUnsafeBufferPointer { bp in
            hiBuf.withUnsafeBufferPointer { hp in
                outBuf.withUnsafeMutableBufferPointer { op in
                    let b = bp.baseAddress!, h = hp.baseAddress!, o = op.baseAddress!
                    for i in 0..<count {
                        let k = i * 4
                        let delta = max(abs(Int(h[k]) - Int(b[k])), max(abs(Int(h[k + 1]) - Int(b[k + 1])), abs(Int(h[k + 2]) - Int(b[k + 2]))))
                        if delta > 8 {
                            o[k] = 255; o[k + 1] = 30; o[k + 2] = 30
                            o[k + 3] = UInt8(min(195, max(110, delta * 2)))
                        }
                    }
                }
            }
        }
        guard let outCtx = CGContext(data: &outBuf, width: w, height: h, bitsPerComponent: 8, bytesPerRow: w * 4, space: cs, bitmapInfo: info),
              let outCG = outCtx.makeImage() else { return nil }
        return NSImage(cgImage: outCG, size: NSSize(width: w, height: h))
    }

    func invalidateSession() {
        lock.lock()
        if let old = session { gc_session_free(old); session = nil }
        currentPath = ""
        lock.unlock()
    }
}
