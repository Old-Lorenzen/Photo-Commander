import SwiftUI
import Photos
import CoreImage

extension DarktableEmbeddedEngine {
    func buildDarktableXMP(for rawURL: URL) -> String {
        let schema = DarktableSchemaStore.shared
        let specMap = Dictionary(uniqueKeysWithValues: schema.modules.map { ($0.id, $0) })
        let enabledList = enabledModules.sorted()
        var historyItems = ""
        for (idx, mod) in enabledList.enumerated() {
            let ver = specMap[mod]?.version ?? 1
            let hex = specMap[mod].map { schema.hexParams(for: $0) } ?? ""
            let paramsAttr = hex.isEmpty ? "" : "\n                darktable:params=\"\(hex)\""
            historyItems += """
               <rdf:li
                darktable:num="\(idx)"
                darktable:operation="\(mod)"
                darktable:enabled="1"
                darktable:modversion="\(ver)"\(paramsAttr)
                darktable:multi_priority="0"
                darktable:multi_name=""/>\n
            """
        }
        return """
        <?xml version="1.0" encoding="UTF-8"?>
        <x:xmpmeta xmlns:x="adobe:ns:meta/" x:xmptk="XMP Core 4.4.0-Exiv2">
         <rdf:RDF xmlns:rdf="http://www.w3.org/1999/02/22-rdf-syntax-ns#">
          <rdf:Description rdf:about=""
            xmlns:darktable="http://darktable.sf.net/"
            darktable:xmp_version="5"
            darktable:raw_params="0"
            darktable:auto_presets_applied="1"
            darktable:history_end="\(enabledList.count)">
           <darktable:history>
            <rdf:Seq>
        \(historyItems)    </rdf:Seq>
           </darktable:history>
          </rdf:Description>
         </rdf:RDF>
        </x:xmpmeta>
        """
    }

    /// Debounced/coalesced darktable render: gives instant local preview first, then runs the
    /// real C pixelpipe once the user pauses. Prevents stacking slow CLI processes on every tick.
    func scheduleDarktableCLIPass(_ store: LibraryStore, delay: TimeInterval = 0.35, previewLongEdge: Int = 1400) {
        pendingCLIWork?.cancel()
        cliGeneration &+= 1
        let gen = cliGeneration
        let work = DispatchWorkItem { [weak self, weak store] in
            guard let self, let store else { return }
            self.commitDarktableCLIPass(store, previewLongEdge: previewLongEdge, generation: gen)
        }
        pendingCLIWork = work
        DispatchQueue.main.asyncAfter(deadline: .now() + delay, execute: work)
    }

    /// Runs the embedded RAW Engine C pixelpipe on the Apple Photos master file with the
    /// current XMP history stack, then hands the rendered CIImage back to Photo Master's viewer.
    func commitDarktableCLIPass(_ store: LibraryStore, previewLongEdge: Int = 1400, generation: Int? = nil) {
        guard let asset = store.selectedAsset, let masterURL = store.currentMasterURL else { return }
        let dtRoot = Bundle.main.bundlePath + "/Contents/Resources/darktable"
        let cli = dtRoot + "/MacOS/raw-render-cli"
        guard FileManager.default.fileExists(atPath: cli) else {
            statusLine = "darktable engine missing in app bundle"
            return
        }

        let workDir = FileManager.default.temporaryDirectory.appendingPathComponent("PM_DT_Render", isDirectory: true)
        let cfgDir = workDir.appendingPathComponent("config", isDirectory: true)
        try? FileManager.default.createDirectory(at: cfgDir, withIntermediateDirectories: true)
        let homeDir = FileManager.default.homeDirectoryForCurrentUser
        let userModels = homeDir.appendingPathComponent(".local/share/darktable/models")
        let cfgModels = cfgDir.appendingPathComponent("models")
        if FileManager.default.fileExists(atPath: userModels.path), !FileManager.default.fileExists(atPath: cfgModels.path) {
            try? FileManager.default.createSymbolicLink(at: cfgModels, withDestinationURL: userModels)
        }
        let userRC = homeDir.appendingPathComponent(".config/darktable/darktablerc")
        let cfgRC = cfgDir.appendingPathComponent("darktablerc")
        if FileManager.default.fileExists(atPath: userRC.path) {
            try? FileManager.default.removeItem(at: cfgRC)
            try? FileManager.default.copyItem(at: userRC, to: cfgRC)
        }
        let safeAssetID = asset.localIdentifier.replacingOccurrences(of: "/", with: "_")
        let xmpURL = workDir.appendingPathComponent("stack_\(safeAssetID).xmp")
        let outTIF = workDir.appendingPathComponent("\(safeAssetID).tif")
        let xmp = buildDarktableXMP(for: masterURL)
        let xmpHash = xmp.hashValue
        let key = "\(asset.localIdentifier)|\(previewLongEdge)|\(xmpHash)"
        if key == lastCLIKey { return }
        try? xmp.write(to: xmpURL, atomically: true, encoding: .utf8)
        try? FileManager.default.removeItem(at: outTIF)
        statusLine = "RAW Studio Engine rendering…"
        let assetID = asset.localIdentifier
        let gen = generation ?? cliGeneration

        DispatchQueue.global(qos: .userInitiated).async {
            var env = ProcessInfo.processInfo.environment
            env["DARKTABLE_DATA_DIR"] = dtRoot + "/share"
            env["DARKTABLE_LIBDIR"] = dtRoot + "/lib"
            env["DARKTABLE_CONFIGDIR"] = cfgDir.path
            let p = Process()
            p.executableURL = URL(fileURLWithPath: cli)
            p.environment = env
            p.arguments = [
                masterURL.path, xmpURL.path, outTIF.path,
                "--width", "\(previewLongEdge)", "--height", "\(previewLongEdge)",
                "--hq", "false", "--apply-custom-presets", "false",
                "--core", "--library", ":memory:", "--configdir", cfgDir.path,
                "--disable-opencl"
            ]
            do {
                try p.run()
                p.waitUntilExit()
            } catch {
                DispatchQueue.main.async {
                    guard self.cliGeneration == gen || generation == nil else { return }
                    self.statusLine = "darktable launch failed: \(error.localizedDescription)"
                }
                return
            }

            let outErr = p.terminationStatus != 0 ? " (exit \(p.terminationStatus))" : ""
            DispatchQueue.main.async {
                guard store.selectedAsset?.localIdentifier == assetID else { return }
                guard generation == nil || self.cliGeneration == gen else { return }
                if FileManager.default.fileExists(atPath: outTIF.path),
                   let dtBase = CIImage(contentsOf: outTIF, options: [.applyOrientationProperty: true]) {
                    self.lastCLIKey = key
                    store.baseCIImage = dtBase
                    store.proxyCIImage = dtBase
                    store.metalRenderer?.loadedAssetID = assetID
                    store.renderPreview(isInteractive: false)
                    self.statusLine = "RAW Studio Engine C-pixelpipe (\(self.enabledModules.count) active)\(outErr) ✓"
                    let stamp = DateFormatter.localizedString(from: Date(), dateStyle: .none, timeStyle: .short)
                    self.historyEntries.append("\(stamp) · RAW C-pixelpipe · \(self.enabledModules.count) modules")
                    if self.historyEntries.count > 40 { self.historyEntries.removeFirst(self.historyEntries.count - 40) }
                } else {
                    self.statusLine = "darktable render failed\(outErr)"
                }
            }
        }
    }
}
