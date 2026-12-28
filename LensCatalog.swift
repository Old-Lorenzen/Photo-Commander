import Foundation

struct LensCalibrationData: Equatable {
    var focal: Double = 0
    var distModel: String = ""
    var a: Double = 0, b: Double = 0, c: Double = 0, k1: Double = 0, k2: Double = 0
    var tcaModel: String = ""
    var kr: Double = 1.0, kb: Double = 1.0
    var vr0: Double = 0, vr1: Double = 0, vr2: Double = 0
    var vigK1: Double = 0, vigK2: Double = 0, vigK3: Double = 0
}

struct LensCatalogEntry: Identifiable, Hashable {
    let id: String
    let maker: String
    let model: String
    let cropFactor: Double
    let isLCP: Bool
    var displayName: String { maker.isEmpty ? model : "\(maker) — \(model)" }
}

final class LensCatalog: @unchecked Sendable {
    static let shared = LensCatalog()
    private(set) var entries: [LensCatalogEntry] = []
    private(set) var makers: [String] = []
    private var calibrations: [String: [LensCalibrationData]] = [:]
    private var loaded = false
    private let lock = NSLock()

    private init() { loadIfNeeded() }

    func loadIfNeeded() {
        lock.lock(); defer { lock.unlock() }
        if loaded { return }; loaded = true
        var found: [String: LensCatalogEntry] = [:]
        let home = FileManager.default.homeDirectoryForCurrentUser.path
        let resPath = Bundle.main.resourcePath ?? ""
        let dirs = [
            "\(resPath)/darktable/Resources/share/lensfun/version_1",
            "\(resPath)/lensfun/version_1",
            "\(home)/Library/Caches/rendercore/lensfun/version_2",
            "\(home)/Library/Caches/rendercore/lensfun/version_1",
            "/opt/homebrew/share/lensfun/version_1",
            "/usr/local/share/lensfun/version_1"
        ]
        for d in dirs {
            guard let files = try? FileManager.default.contentsOfDirectory(atPath: d) else { continue }
            for f in files where f.hasSuffix(".xml") {
                guard let txt = try? String(contentsOfFile: "\(d)/\(f)", encoding: .utf8) else { continue }
                parseXML(txt, into: &found)
            }
        }
        let sorted = found.values.sorted { $0.maker != $1.maker ? $0.maker.localizedStandardCompare($1.maker) == .orderedAscending : $0.model.localizedStandardCompare($1.model) == .orderedAscending }
        entries = sorted
        makers = Array(Set(sorted.map(\.maker))).sorted { $0.localizedStandardCompare($1) == .orderedAscending }
    }

    private func parseXML(_ xml: String, into out: inout [String: LensCatalogEntry]) {
        var idx = xml.startIndex
        while let s = xml.range(of: "<lens>", range: idx..<xml.endIndex), let e = xml.range(of: "</lens>", range: s.upperBound..<xml.endIndex) {
            let blk = String(xml[s.upperBound..<e.lowerBound]); idx = e.upperBound
            let maker = tag("maker", blk), model = tag("model", blk)
            guard !model.isEmpty else { continue }
            let crop = Double(tag("cropfactor", blk)) ?? 1.0
            let key = "db:\(model)"
            if out[key] == nil { out[key] = LensCatalogEntry(id: key, maker: maker.isEmpty ? "Other" : maker, model: model, cropFactor: crop, isLCP: false) }
            let cals = parseCalibrations(blk)
            if !cals.isEmpty && (calibrations[model]?.isEmpty ?? true) { calibrations[model] = cals }
        }
    }

    private func parseCalibrations(_ blk: String) -> [LensCalibrationData] {
        var list: [LensCalibrationData] = []
        var idx = blk.startIndex
        while let s = blk.range(of: "<distortion ", range: idx..<blk.endIndex), let e = blk.range(of: ">", range: s.upperBound..<blk.endIndex) {
            let attrs = String(blk[s.upperBound..<e.lowerBound]); idx = e.upperBound
            var c = LensCalibrationData()
            c.focal = Double(attr("focal", attrs)) ?? 0
            c.distModel = attr("model", attrs)
            c.a = Double(attr("a", attrs)) ?? 0; c.b = Double(attr("b", attrs)) ?? 0; c.c = Double(attr("c", attrs)) ?? 0
            c.k1 = Double(attr("k1", attrs)) ?? 0; c.k2 = Double(attr("k2", attrs)) ?? 0
            list.append(c)
        }
        idx = blk.startIndex
        while let s = blk.range(of: "<tca ", range: idx..<blk.endIndex), let e = blk.range(of: ">", range: s.upperBound..<blk.endIndex) {
            let attrs = String(blk[s.upperBound..<e.lowerBound]); idx = e.upperBound
            let f = Double(attr("focal", attrs)) ?? 0
            let kr = Double(attr("kr", attrs)) ?? (1.0 + (Double(attr("vr0", attrs)) ?? 0))
            let kb = Double(attr("kb", attrs)) ?? (1.0 + (Double(attr("vb0", attrs)) ?? 0))
            if let i = list.indices.min(by: { abs(list[$0].focal - f) < abs(list[$1].focal - f) }) {
                list[i].tcaModel = attr("model", attrs); list[i].kr = kr; list[i].kb = kb
            } else {
                var c = LensCalibrationData(); c.focal = f; c.tcaModel = attr("model", attrs); c.kr = kr; c.kb = kb; list.append(c)
            }
        }
        idx = blk.startIndex
        while let s = blk.range(of: "<vignetting ", range: idx..<blk.endIndex), let e = blk.range(of: ">", range: s.upperBound..<blk.endIndex) {
            let attrs = String(blk[s.upperBound..<e.lowerBound]); idx = e.upperBound
            let f = Double(attr("focal", attrs)) ?? 0
            let k1 = Double(attr("k1", attrs)) ?? 0, k2 = Double(attr("k2", attrs)) ?? 0, k3 = Double(attr("k3", attrs)) ?? 0
            if let i = list.indices.min(by: { abs(list[$0].focal - f) < abs(list[$1].focal - f) }) {
                list[i].vigK1 = k1; list[i].vigK2 = k2; list[i].vigK3 = k3
            } else {
                var c = LensCalibrationData(); c.focal = f; c.vigK1 = k1; c.vigK2 = k2; c.vigK3 = k3; list.append(c)
            }
        }
        return list
    }

    private func tag(_ t: String, _ s: String) -> String {
        guard let a = s.range(of: "<\(t)>"), let b = s.range(of: "</\(t)>", range: a.upperBound..<s.endIndex) else { return "" }
        return String(s[a.upperBound..<b.lowerBound]).replacingOccurrences(of: "&amp;", with: "&").trimmingCharacters(in: .whitespacesAndNewlines)
    }

    private func attr(_ name: String, _ s: String) -> String {
        guard let r = s.range(of: "\(name)=\"") else { return "" }
        guard let end = s.range(of: "\"", range: r.upperBound..<s.endIndex) else { return "" }
        return String(s[r.upperBound..<end.lowerBound])
    }

    func calibration(forModel model: String, focalLength: Double) -> LensCalibrationData? {
        loadIfNeeded()
        guard let list = calibrations[model], !list.isEmpty else { return nil }
        if focalLength <= 0 { return list.first }
        return list.min(by: { abs($0.focal - focalLength) < abs($1.focal - focalLength) })
    }

    func matchExifLens(_ exifLens: String) -> LensCatalogEntry? {
        loadIfNeeded()
        let raw = exifLens.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        guard !raw.isEmpty, raw != "—" else { return nil }
        if let exact = entries.first(where: { $0.model.lowercased() == raw || "\($0.maker.lowercased()) \($0.model.lowercased())" == raw }) { return exact }

        // Fjern EXIF-fyldord som "zoom", "nikkor", "ed", "if" der ofte afviger mellem kamera EXIF og Lensfun XML
        let stopWords: Set<String> = ["zoom", "lens", "ed", "if", "asph", "aspherical", "hsm", "usm", "stm", "dg", "dn", "di", "vc", "usd", "os", "is", "g", "d", "n"]
        let cleaned = raw.replacingOccurrences(of: "zoom-nikkor", with: "nikkor")
                         .replacingOccurrences(of: "zoom nikkor", with: "nikkor")
                         .replacingOccurrences(of: ".0", with: "")
        let tokens = cleaned.split(whereSeparator: { !$0.isLetter && !$0.isNumber && $0 != "." })
            .map(String.init)
            .filter { $0.count >= 2 && !stopWords.contains($0) }
        guard !tokens.isEmpty else { return nil }

        // 1. Prøv fuldt match på alle nøgletokens
        let strict = entries.filter { e in
            let h = "\(e.maker) \(e.model)".lowercased().replacingOccurrences(of: ".0", with: "")
            return tokens.allSatisfy { h.contains($0) }
        }
        if let bestStrict = strict.min(by: { abs("\($0.maker) \($0.model)".count - cleaned.count) < abs("\($1.maker) \($1.model)".count - cleaned.count) }) {
            return bestStrict
        }

        // 2. Fallback: Bedste overlap-score på brændvidde + mærke/blænde
        var bestEntry: LensCatalogEntry? = nil
        var bestScore = 0
        for e in entries {
            let h = "\(e.maker) \(e.model)".lowercased().replacingOccurrences(of: ".0", with: "")
            var score = 0
            for t in tokens {
                if h.contains(t) {
                    score += t.contains("mm") ? 5 : 2
                }
            }
            if score > bestScore && score >= max(4, tokens.count) {
                bestScore = score
                bestEntry = e
            }
        }
        return bestEntry
    }
}
