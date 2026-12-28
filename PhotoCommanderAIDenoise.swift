import Foundation
import Darwin
import Photos
import CoreImage
import AppKit

final class DenoiseWorkerManager: @unchecked Sendable {
    static let shared = DenoiseWorkerManager()
    private let lock = NSLock()
    private var process: Process?
    private var stdinPipe: FileHandle?
    private var stdoutPipe: FileHandle?

    private func readPipeChunk(_ fh: FileHandle, timeoutMs: Int32) -> Data? {
        var pfd = pollfd(fd: fh.fileDescriptor, events: Int16(POLLIN), revents: 0)
        return poll(&pfd, 1, timeoutMs) > 0 ? fh.availableData : nil
    }

    func runJob(pythonURL: URL, scriptURL: URL, inputPath: String, outputPath: String, weightsPath: String, luma: Double, chroma: Double, prefix: String, onProgress: @escaping @Sendable (Double, String) -> Void) -> Bool {
        lock.lock()
        defer { lock.unlock() }
        if process == nil || !(process?.isRunning ?? false) {
            let p = Process(); p.executableURL = pythonURL; p.arguments = [scriptURL.path, "--worker"]
            let inP = Pipe(), outP = Pipe()
            p.standardInput = inP; p.standardOutput = outP
            FileManager.default.createFile(atPath: "/tmp/aperture_denoise.log", contents: nil)
            p.standardError = FileHandle(forWritingAtPath: "/tmp/aperture_denoise.log") ?? FileHandle.nullDevice
            do {
                try p.run()
                var buf = Data()
                var ready = false
                while let chunk = readPipeChunk(outP.fileHandleForReading, timeoutMs: 30_000) {
                    if chunk.isEmpty { break }
                    buf.append(chunk)
                    if let s = String(data: buf, encoding: .utf8), s.contains("READY") { ready = true; break }
                }
                if !ready { p.terminate(); process = nil; stdinPipe = nil; stdoutPipe = nil; return false }
                process = p; stdinPipe = inP.fileHandleForWriting; stdoutPipe = outP.fileHandleForReading
            } catch { process = nil; return false }
        }
        guard let stdin = stdinPipe, let stdout = stdoutPipe,
              let cmdData = "\(inputPath)\t\(outputPath)\t\(weightsPath)\t\(String(format: "%.3f", luma))\t\(String(format: "%.3f", chroma))\t\(prefix)\n".data(using: .utf8) else { return false }
        do { try stdin.write(contentsOf: cmdData) } catch { process = nil; stdinPipe = nil; stdoutPipe = nil; return false }
        var dataBuf = Data()
        while true {
            guard let chunk = readPipeChunk(stdout, timeoutMs: 180_000), !chunk.isEmpty else {
                process?.terminate(); process = nil; stdinPipe = nil; stdoutPipe = nil; return false
            }
            dataBuf.append(chunk)
            while let nlIdx = dataBuf.firstIndex(of: 0x0A) {
                let lineData = dataBuf.subdata(in: 0..<nlIdx)
                dataBuf.removeSubrange(0...nlIdx)
                let line = (String(data: lineData, encoding: .utf8) ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
                if line.hasPrefix("PROGRESS:") {
                    let parts = line.split(separator: ":", maxSplits: 2)
                    if parts.count >= 2, let pct = Double(parts[1]) { onProgress(pct, parts.count == 3 ? String(parts[2]) : "AI Denoising...") }
                } else if line == "OK" { return true }
                else if line.hasPrefix("ERR:") { return false }
            }
        }
    }
}
extension LibraryStore {
    func runRawForgeDenoise(model: String = "NIND", lumi: Double = 0.85, chroma: Double = 1.0) {
        if rawForgeProgress != nil { return }

        var targets: [PHAsset]
        if isAllSelected {
            targets = assets
        } else if !selectedAssetIDs.isEmpty {
            let idSet = selectedAssetIDs
            targets = assets.filter { idSet.contains($0.localIdentifier) }
        } else if let single = selectedAsset {
            targets = [single]
        } else {
            targets = []
        }

        if targets.isEmpty {
            statusText = "No photos selected for AI Denoise"
            return
        }

        let lowModel = model.lowercased()
        let isSCUNet = lowModel.contains("scunet")
        let isNAFNet = lowModel.contains("nafnet")
        if lowModel.contains("superai") || lowModel.contains("okeinla") {
            statusText = "SuperAI denoise is no longer available — using NIND Neural Engine"
        }
        let modelTag = isSCUNet ? "SCUNet" : (isNAFNet ? "NAFNet" : "NIND")
        let displayModelTag = isSCUNet ? "Deep AI" : (isNAFNet ? "Studio AI" : "Natural")
        let weightFileName = isSCUNet ? "scunet_color_real_psnr.pth" : (isNAFNet ? "NAFNet-SIDD-width64.pth" : "nind_denoise_utnet.onnx")

        let fm = FileManager.default
        let homeStudio = fm.homeDirectoryForCurrentUser.appendingPathComponent("Desktop/Photo Comandor")
        let projectRoot = URL(fileURLWithPath: "/Volumes/Master Foto Drive/Photo Commander")
        let resDir = Bundle.main.resourceURL ?? projectRoot
        let pythonCandidates = [
            resDir.appendingPathComponent("venv/bin/python"),
            resDir.appendingPathComponent(".venv/bin/python"),
            projectRoot.appendingPathComponent(".venv/bin/python"),
            homeStudio.appendingPathComponent(".venv/bin/python")
        ]
        let pythonURL = pythonCandidates.first(where: { fm.fileExists(atPath: $0.path) }) ?? projectRoot.appendingPathComponent(".venv/bin/python")
        let scriptCandidates = [
            resDir.appendingPathComponent("run_denoise.py"),
            projectRoot.appendingPathComponent("run_denoise.py"),
            homeStudio.appendingPathComponent("run_denoise.py")
        ]
        let scriptURL = scriptCandidates.first(where: { fm.fileExists(atPath: $0.path) }) ?? projectRoot.appendingPathComponent("run_denoise.py")
        let weightCandidates = [
            resDir.appendingPathComponent("Models/\(weightFileName)"),
            resDir.appendingPathComponent("models/\(weightFileName)"),
            projectRoot.appendingPathComponent("Models/\(weightFileName)"),
            projectRoot.appendingPathComponent("models/\(weightFileName)"),
            homeStudio.appendingPathComponent("Models/\(weightFileName)"),
            homeStudio.appendingPathComponent("models/\(weightFileName)")
        ]
        let weightsURL = weightCandidates.first(where: { fm.fileExists(atPath: $0.path) }) ?? projectRoot.appendingPathComponent("Models/\(weightFileName)")

        guard FileManager.default.fileExists(atPath: weightsURL.path) else {
            statusText = "Missing weights: \(Bundle.main.resourcePath ?? NSHomeDirectory() + "/Desktop/Photo Comandor")/models/\(weightFileName)"
            return
        }

        let cacheDir = FileManager.default.urls(for: .cachesDirectory, in: .userDomainMask).first!
            .appendingPathComponent("PhotoCommanderAIDenoise", isDirectory: true)
        try? FileManager.default.createDirectory(at: cacheDir, withIntermediateDirectories: true)

        let effectiveLuma = lumi > 0.001 ? min(1.0, lumi) : 0.85
        let effectiveChroma = chroma > 0.001 ? min(1.0, chroma) : 1.0
        let total = targets.count

        rawForgeProgress = 0.01
        rawForgeLabel = total > 1 ? "Batch \(modelTag) (1/\(total))..." : "AI Denoise (\(modelTag) MPS)..."

        Task.detached(priority: .userInitiated) {
            let srgb = (CGColorSpace(name: CGColorSpace.sRGB) ?? CGColorSpaceCreateDeviceRGB())
            let ciCtx = self.ciContext
            var succeeded = 0

            for (idx, asset) in targets.enumerated() {
                let assetID = asset.localIdentifier
                let safeID = assetID.replacingOccurrences(of: "/", with: "_")
                let prefix = total > 1 ? "[\(idx + 1)/\(total)] \(modelTag) " : "\(modelTag) "

                await MainActor.run {
                    let baseFrac = Double(idx) / Double(total)
                    self.rawForgeProgress = max(0.01, baseFrac)
                    self.rawForgeLabel = "\(prefix)Preparing color-managed RAW..."
                }

                guard let masterURL = await self.resolveMasterURLForDenoise(asset: asset) else {
                    continue
                }

                let tempInputURL = cacheDir.appendingPathComponent("\(safeID)_in16.tiff")
                let outputURL = cacheDir.appendingPathComponent("\(safeID)_\(modelTag.lowercased()).tiff")

                guard self.exportCalibrated16BitTIFF(from: masterURL, to: tempInputURL, context: ciCtx, colorSpace: srgb) else {
                    continue
                }

                let ok = DenoiseWorkerManager.shared.runJob(
                    pythonURL: pythonURL, scriptURL: scriptURL,
                    inputPath: tempInputURL.path, outputPath: outputURL.path,
                    weightsPath: weightsURL.path, luma: effectiveLuma, chroma: effectiveChroma, prefix: prefix
                ) { itemPct, msg in
                    let overall = (Double(idx) + itemPct) / Double(max(1, total))
                    Task { @MainActor in self.rawForgeProgress = overall; self.rawForgeLabel = msg }
                }

                try? FileManager.default.removeItem(at: tempInputURL)

                if ok && FileManager.default.fileExists(atPath: outputURL.path) {
                    succeeded += 1
                    let thumbImg = self.buildDenoisedGridThumbnail(from: outputURL, context: ciCtx)
                    await MainActor.run {
                        self.rawForgeOverrides[assetID] = outputURL
                        // Keep the denoise as a named version so Original (RAW) stays one click away.
                        self.registerAIDenoiseVersion(for: assetID, outputURL: outputURL, modelTag: displayModelTag)
                        if let thumbImg = thumbImg {
                            self.editedThumbnails[assetID] = thumbImg
                        }
                        self.saveSidecar(for: assetID)
                        if self.selectedAsset?.localIdentifier == assetID {
                            if let denoisedCI = CIImage(contentsOf: outputURL, options: [.applyOrientationProperty: true]) {
                                let maxDim = max(denoisedCI.extent.width, denoisedCI.extent.height)
                                let cap: CGFloat = 4096.0
                                let cappedProxy = maxDim > cap
                                    ? denoisedCI.transformed(by: CGAffineTransform(scaleX: cap / maxDim, y: cap / maxDim))
                                    : denoisedCI
                                let linearDenoised = cappedProxy
                                    
                                    .insertingIntermediate(cache: true)
                                self.baseCIImage = denoisedCI
                                self.proxyCIImage = linearDenoised
                                let dKey = self.rawDecodeKey(url: outputURL, recipe: self.recipe)
                                self.storeDecodedRaw(linearDenoised, key: dKey)
                                self.cachedRawCI = linearDenoised
                                self.lastRawKey = dKey
                                self.cachedHeavyCI = nil
                                self.lastHeavyKey = ""
                                MainActor.assumeIsolated {
                                    DarktableEmbeddedEngine.shared.loadFromRecipe(self.recipe)
                                }
                            }
                            self.renderPreview()
                        }
                    }
                }
            }

            await MainActor.run {
                self.rawForgeProgress = nil
                self.rawForgeLabel = ""
                if succeeded > 0 {
                    self.statusText = total > 1
                        ? "Batch \(displayModelTag) Denoise complete (\(succeeded)/\(total) photos)"
                        : "\(displayModelTag) AI Denoise complete (16-bit sRGB)"
                } else {
                    self.statusText = "\(modelTag) AI Denoise failed"
                }
            }
        }
    }

    private nonisolated func resolveMasterURLForDenoise(asset: PHAsset) async -> URL? {
        await withCheckedContinuation { cont in
            let req = PHContentEditingInputRequestOptions()
            req.isNetworkAccessAllowed = true
            req.canHandleAdjustmentData = { _ in true }
            asset.requestContentEditingInput(with: req) { input, _ in
                cont.resume(returning: input?.fullSizeImageURL)
            }
        }
    }

    private nonisolated func exportCalibrated16BitTIFF(from sourceURL: URL, to destURL: URL, context: CIContext, colorSpace: CGColorSpace) -> Bool {
        var ciImage: CIImage?
        if let rawFilter = CIRAWFilter(imageURL: sourceURL) {
            rawFilter.baselineExposure = 0.0
            let nat = rawFilter.nativeSize
            let maxNat = max(nat.width, nat.height)
            if maxNat > 4096.0 {
                rawFilter.scaleFactor = Float(4096.0 / maxNat)
            }
            ciImage = rawFilter.outputImage
        }
        if ciImage == nil {
            ciImage = CIImage(contentsOf: sourceURL, options: [.applyOrientationProperty: true])
        }
        guard let img = ciImage else { return false }
        do {
            try context.writeTIFFRepresentation(of: img, to: destURL, format: .RGBA16, colorSpace: colorSpace, options: [:])
            return true
        } catch {
            return false
        }
    }

    private nonisolated func buildDenoisedGridThumbnail(from tiffURL: URL, context: CIContext) -> NSImage? {
        guard let ci = CIImage(contentsOf: tiffURL) else { return nil }
        let maxSide = max(ci.extent.width, ci.extent.height)
        let scale = maxSide > 600 ? (600.0 / maxSide) : 1.0
        let scaled = scale < 1.0 ? ci.transformed(by: CGAffineTransform(scaleX: scale, y: scale)) : ci
        guard let cg = context.createCGImage(scaled, from: scaled.extent) else { return nil }
        return NSImage(cgImage: cg, size: NSSize(width: cg.width, height: cg.height))
    }

    private nonisolated func executeNAFNetProcess(
        pythonURL: URL,
        scriptURL: URL,
        inputURL: URL,
        outputURL: URL,
        weightsURL: URL,
        luma: Double,
        chroma: Double,
        prefix: String,
        batchIndex: Int,
        batchTotal: Int
    ) async -> Bool {
        await withCheckedContinuation { cont in
            let process = Process()
            process.executableURL = pythonURL
            process.arguments = [
                scriptURL.path,
                "--input", inputURL.path,
                "--output", outputURL.path,
                "--weights", weightsURL.path,
                "--luma", String(format: "%.3f", luma),
                "--chroma", String(format: "%.3f", chroma),
                "--prefix", prefix
            ]

            let pipe = Pipe()
            process.standardOutput = pipe
            process.standardError = pipe
            let handle = pipe.fileHandleForReading

            handle.readabilityHandler = { fh in
                let data = fh.availableData
                guard !data.isEmpty, let chunk = String(data: data, encoding: .utf8) else { return }
                for line in chunk.components(separatedBy: .newlines) where line.hasPrefix("PROGRESS:") {
                    let parts = line.split(separator: ":", maxSplits: 2)
                    if parts.count >= 2, let itemPct = Double(parts[1]) {
                        let msg = parts.count == 3 ? String(parts[2]) : "AI Denoising..."
                        let overall = (Double(batchIndex) + itemPct) / Double(max(1, batchTotal))
                        Task { @MainActor in
                            self.rawForgeProgress = overall
                            self.rawForgeLabel = msg
                        }
                    }
                }
            }

            do {
                try process.run()
                process.waitUntilExit()
                handle.readabilityHandler = nil
                cont.resume(returning: process.terminationStatus == 0)
            } catch {
                handle.readabilityHandler = nil
                cont.resume(returning: false)
            }
        }
    }
}

