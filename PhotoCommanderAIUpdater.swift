import Foundation
import CryptoKit
import SwiftUI

enum AIModelUpdateState: Equatable {
    case unknown
    case checking
    case upToDate
    case updateAvailable(String)
    case notInstalled
    case error(String)
}

@MainActor
struct ModelDownloadProgress: Equatable {
    var downloadedBytes: Int64 = 0
    var totalBytes: Int64 = 0
    var bytesPerSec: Double = 0

    var fraction: Double {
        guard totalBytes > 0 else { return 0 }
        return min(0.99, max(0.0, Double(downloadedBytes) / Double(totalBytes)))
    }

    var formattedCountdown: String {
        let dlMB = Double(downloadedBytes) / 1_048_576.0
        let totMB = Double(max(downloadedBytes, totalBytes)) / 1_048_576.0
        let sizePart = totMB >= 1024
            ? String(format: "%.2f / %.2f GB", dlMB / 1024.0, totMB / 1024.0)
            : String(format: "%.1f / %.0f MB", dlMB, totMB)
        if bytesPerSec > 10_000, totalBytes > downloadedBytes {
            let remSec = Int(ceil(Double(totalBytes - downloadedBytes) / bytesPerSec))
            let etaStr = remSec >= 60 ? "\(remSec / 60)m \(remSec % 60)s" : "\(remSec)s"
            let spdMB = bytesPerSec / 1_048_576.0
            return String(format: "%@ • %.1f MB/s • ~%@ left", sizePart, spdMB, etaStr)
        }
        return sizePart
    }
}

final class AIModelUpdater: ObservableObject {
    static let shared = AIModelUpdater()

    @Published var states: [String: AIModelUpdateState] = [:]
    @Published var progressByID: [String: ModelDownloadProgress] = [:]
    private var monitorTasks: [String: Task<Void, Never>] = [:]
    @Published var isCheckingAll: Bool = false
    @Published var lastCheckedText: String = "Never checked"
    @Published var newDenoiseReleaseNote: String? = nil

    private let gcModelsDir: URL = FileManager.default.urls(for: .cachesDirectory, in: .userDomainMask).first!
        .appendingPathComponent("greycard/models", isDirectory: true)

    private let fallbackRemoteURLs: [String: (url: String, sha: String)] = [
        "birefnet-lite-2024-fp16-webgpu": ("https://huggingface.co", "0a019d6ba73c9cedc9a251f8c9390b196ff6399acd281a2872692861abbd78c2"),
        "birefnet-lite-2024-fp16": ("https://huggingface.co", "d39b897ceb16ae654c1731f3dba0cf9b368d9cae74b5a57459b455cc8bfec402"),
        "eomt-s-coco-panoptic-640": ("https://huggingface.co", "805ed0fb363784811a7f3979335c2c64a7d40f91ae943326f79a56ff477f372d"),
        "sam2.1-hiera-small-fp32": ("https://huggingface.co", "aacf1f7137bb6fffcf6bf166abcfabe28f57a76059254f3fb611c4a64a208119"),
        "sam3-fp16-top16-1": ("https://huggingface.co", "dd4733a6882264d0ab00599acd6ece3dd700f9b61b7976369b956ce41d88c23d"),
        "big-lama-dynamic-fp32": ("https://huggingface.co", "5f39f5e80b91596fd50f3227858c97912dabc0ffbd4796f21ca688529abb8771"),
        "greycard-denoise-fast-v19": ("https://huggingface.co", "319d024a39d3e31c95e99c91bb5c089691707cbf13f4f077c1c6e49d10235c49"),
        "greycard-denoise-balanced-v15": ("https://huggingface.co", "f5845119e0b0ee63c57aad38129aed1c8925e60ec9b7838c6b7a0fa23a84a546"),
        "greycard-denoise-best-v20": ("https://huggingface.co", "c20aed71a45b2a984570e09d8456c54ce8eff43a334b54c7ebb480c21518f9be")
    ]

    var outdatedModelIDs: [String] {
        states.compactMap { k, v in
            if case .updateAvailable = v { return k }
            return nil
        }
    }

    func checkAllModels(ids: [String], installedMap: [String: Bool]) {
        guard !isCheckingAll else { return }
        isCheckingAll = true
        newDenoiseReleaseNote = nil
        for id in ids {
            states[id] = (installedMap[id] ?? false) ? .checking : .notInstalled
        }

        Task {
            let installedIDs = ids.filter { installedMap[$0] ?? false }
            for id in ids where !(installedMap[id] ?? false) {
                self.states[id] = .notInstalled
            }
            await withTaskGroup(of: (String, AIModelUpdateState).self) { group in
                for id in installedIDs {
                    group.addTask {
                        let res = await self.checkSingleModel(id: id)
                        return (id, res)
                    }
                }
                for await (id, res) in group {
                    self.states[id] = res
                }
            }
            await self.checkNewerDenoiseVersions()
            let fmt = DateFormatter()
            fmt.timeStyle = .short
            self.lastCheckedText = "Checked at \(fmt.string(from: Date()))"
            self.isCheckingAll = false
        }
    }

    private func parseLicenseEntry(for id: String) -> (mainURL: String, localSHA: String)? {
        let licURL = gcModelsDir.appendingPathComponent(id).appendingPathComponent("LICENSE.txt")
        if let txt = try? String(contentsOf: licURL, encoding: .utf8) {
            let lines = txt.components(separatedBy: .newlines)
            var lastSHA = ""
            for line in lines {
                let trimmed = line.trimmingCharacters(in: .whitespaces)
                if let shaRange = trimmed.range(of: "sha256 ") {
                    let sub = trimmed[shaRange.upperBound...]
                    lastSHA = String(sub.prefix(64)).lowercased()
                }
                if trimmed.hasPrefix("from https://huggingface.co"), !lastSHA.isEmpty {
                    let rawURL = String(trimmed.dropFirst(5))
                    if let resRange = rawURL.range(of: "/resolve/") {
                        let afterResolve = rawURL[resRange.upperBound...]
                        if let slashIdx = afterResolve.firstIndex(of: "/") {
                            let mainURL = String(rawURL[..<resRange.upperBound]) + "main" + String(afterResolve[slashIdx...])
                            return (mainURL, lastSHA)
                        }
                    }
                }
            }
        }
        if let fb = fallbackRemoteURLs[id] { return (fb.url, fb.sha) }
        return nil
    }

    private func checkSingleModel(id: String) async -> AIModelUpdateState {
        guard let target = parseLicenseEntry(for: id),
              target.mainURL.contains("/resolve/"),
              let url = URL(string: target.mainURL) else {
            return .upToDate
        }
        var req = URLRequest(url: url)
        req.httpMethod = "HEAD"
        req.timeoutInterval = 12
        do {
            let (_, resp) = try await URLSession.shared.data(for: req)
            guard let http = resp as? HTTPURLResponse else { return .error("No response") }
            if http.statusCode == 404 { return .updateAvailable("Moved upstream") }
            guard (200...399).contains(http.statusCode) else { return .error("HTTP \(http.statusCode)") }
            let linkedEtag = (http.value(forHTTPHeaderField: "X-Linked-Etag") ?? http.value(forHTTPHeaderField: "ETag") ?? "")
                .replacingOccurrences(of: "\"", with: "")
                .lowercased()
            if linkedEtag.count == 64 && linkedEtag != target.localSHA {
                return .updateAvailable("New weights on Hugging Face")
            }
            return .upToDate
        } catch {
            return .error("Offline")
        }
    }

    private func checkNewerDenoiseVersions() async {
        guard let url = URL(string: "https://huggingface.co") else { return }
        var req = URLRequest(url: url)
        req.timeoutInterval = 10
        do {
            let (data, _) = try await URLSession.shared.data(for: req)
            if let obj = try JSONSerialization.jsonObject(with: data) as? [String: Any],
               let siblings = obj["siblings"] as? [[String: Any]] {
                let files = siblings.compactMap { $0["rfilename"] as? String }
                let versions = files.compactMap { name -> Int? in
                    guard name.hasPrefix("denoise-v"), name.hasSuffix(".onnx"), !name.contains("fp16") else { return nil }
                    let numStr = name.replacingOccurrences(of: "denoise-v", with: "").replacingOccurrences(of: ".onnx", with: "")
                    return Int(numStr)
                }
                if let maxVer = versions.max(), maxVer > 20 {
                    self.newDenoiseReleaseNote = "Newer Greycard Denoise v\(maxVer) detected upstream!"
                }
            }
        } catch {}
    }

    static func expectedBytes(for id: String) -> Int64 {
        let table: [String: Int64] = [
            "birefnet-lite-2024-fp16-webgpu": 114 * 1_048_576,
            "birefnet-lite-2024-fp16": 114 * 1_048_576,
            "sam2.1-hiera-small-fp32": 184 * 1_048_576,
            "sam3-fp16-top16-1": 1_024 * 1_048_576,
            "eomt-s-coco-panoptic-640": 96 * 1_048_576,
            "da3-metric-large-1": 2_048 * 1_048_576,
            "big-lama-dynamic-fp32": 209 * 1_048_576,
            "rorem-mixed-fp16": 5_632 * 1_048_576,
            "rorem-mixed-fast-fp16": 400 * 1_048_576,
            "greycard-denoise-fast-v19": 5 * 1_048_576,
            "greycard-denoise-balanced-v15": 9 * 1_048_576,
            "greycard-denoise-best-v20": 20 * 1_048_576
        ]
        return table[id] ?? 100 * 1_048_576
    }

    private nonisolated static func directorySizeBytes(_ dir: URL) -> Int64 {
        let fm = FileManager.default
        guard let en = fm.enumerator(at: dir, includingPropertiesForKeys: [.fileSizeKey, .isRegularFileKey]) else { return 0 }
        var total: Int64 = 0
        for case let fileURL as URL in en {
            if let vals = try? fileURL.resourceValues(forKeys: [.fileSizeKey, .isRegularFileKey]),
               vals.isRegularFile == true, let sz = vals.fileSize {
                total += Int64(sz)
            }
        }
        return total
    }

    func startProgressMonitor(for id: String) {
        monitorTasks[id]?.cancel()
        let targetDir = gcModelsDir.appendingPathComponent(id, isDirectory: true)
        let total = Self.expectedBytes(for: id)
        progressByID[id] = ModelDownloadProgress(downloadedBytes: 0, totalBytes: total, bytesPerSec: 0)
        monitorTasks[id] = Task {
            let startTime = Date()
            var emaSpeed: Double = 0
            var lastBytes: Int64 = 0
            var lastTick = startTime
            while !Task.isCancelled {
                try? await Task.sleep(nanoseconds: 250_000_000)
                if Task.isCancelled { break }
                let curBytes = Self.directorySizeBytes(targetDir)
                let now = Date()
                let dt = max(0.05, now.timeIntervalSince(lastTick))
                let instSpeed = Double(max(0, curBytes - lastBytes)) / dt
                emaSpeed = emaSpeed == 0 ? instSpeed : (emaSpeed * 0.65 + instSpeed * 0.35)
                lastBytes = curBytes
                lastTick = now
                self.progressByID[id] = ModelDownloadProgress(
                    downloadedBytes: curBytes,
                    totalBytes: max(total, curBytes),
                    bytesPerSec: emaSpeed
                )
            }
        }
    }

    func stopProgressMonitor(for id: String) {
        monitorTasks[id]?.cancel()
        monitorTasks.removeValue(forKey: id)
        progressByID.removeValue(forKey: id)
    }


    nonisolated static var isDeltaUpdatesEnabled: Bool {
        UserDefaults.standard.object(forKey: "pcUseDeltaModelUpdates") as? Bool ?? true
    }

    private nonisolated static func sha256Hex(of fileURL: URL) -> String? {
        guard let stream = InputStream(url: fileURL) else { return nil }
        stream.open(); defer { stream.close() }
        var hasher = SHA256()
        let bufSize = 1024 * 1024
        let buf = UnsafeMutablePointer<UInt8>.allocate(capacity: bufSize)
        defer { buf.deallocate() }
        while stream.hasBytesAvailable {
            let n = stream.read(buf, maxLength: bufSize)
            if n < 0 { return nil }
            if n == 0 { break }
            hasher.update(bufferPointer: UnsafeRawBufferPointer(start: buf, count: n))
        }
        return hasher.finalize().map { String(format: "%02x", $0) }.joined()
    }

    nonisolated func tryDeltaPatch(id: String) -> Bool {
        guard Self.isDeltaUpdatesEnabled,
              let target = parseLicenseEntry(for: id),
              target.mainURL.contains("/resolve/"),
              let remoteURL = URL(string: target.mainURL),
              FileManager.default.fileExists(atPath: "/usr/bin/bspatch") else { return false }

        let fm = FileManager.default
        let modelDir = gcModelsDir.appendingPathComponent(id, isDirectory: true)
        let fileName = remoteURL.lastPathComponent
        let localModelFile = modelDir.appendingPathComponent(fileName)
        guard fm.fileExists(atPath: localModelFile.path),
              let currentSHA = Self.sha256Hex(of: localModelFile),
              currentSHA == target.localSHA else { return false }

        let sem = DispatchSemaphore(value: 0)
        nonisolated(unsafe) var remoteSHA = ""
        var headReq = URLRequest(url: remoteURL)
        headReq.httpMethod = "HEAD"
        headReq.timeoutInterval = 10
        URLSession.shared.dataTask(with: headReq) { _, resp, _ in
            if let http = resp as? HTTPURLResponse, (200...399).contains(http.statusCode) {
                remoteSHA = (http.value(forHTTPHeaderField: "X-Linked-Etag") ?? http.value(forHTTPHeaderField: "ETag") ?? "")
                    .replacingOccurrences(of: "\"", with: "").lowercased()
            }
            sem.signal()
        }.resume()
        _ = sem.wait(timeout: .now() + 12.0)
        guard remoteSHA.count == 64, remoteSHA != currentSHA else { return false }

        guard let patchURL = URL(string: target.mainURL + ".bspatch") else { return false }
        let tmpDir = fm.temporaryDirectory.appendingPathComponent("DeltaPatch_\(UUID().uuidString)", isDirectory: true)
        try? fm.createDirectory(at: tmpDir, withIntermediateDirectories: true)
        defer { try? fm.removeItem(at: tmpDir) }

        let patchFile = tmpDir.appendingPathComponent("model.bspatch")
        let patchedFile = tmpDir.appendingPathComponent(fileName)

        let dlSem = DispatchSemaphore(value: 0)
        nonisolated(unsafe) var downloadedPatch = false
        var dlReq = URLRequest(url: patchURL)
        dlReq.timeoutInterval = 30
        URLSession.shared.downloadTask(with: dlReq) { tmpURL, resp, _ in
            if let http = resp as? HTTPURLResponse, (200...299).contains(http.statusCode), let tmpURL {
                try? fm.moveItem(at: tmpURL, to: patchFile)
                downloadedPatch = fm.fileExists(atPath: patchFile.path)
            }
            dlSem.signal()
        }.resume()
        _ = dlSem.wait(timeout: .now() + 35.0)
        guard downloadedPatch else { return false }

        let proc = Process()
        proc.executableURL = URL(fileURLWithPath: "/usr/bin/bspatch")
        proc.arguments = [localModelFile.path, patchedFile.path, patchFile.path]
        do {
            try proc.run()
            proc.waitUntilExit()
            guard proc.terminationStatus == 0,
                  let newSHA = Self.sha256Hex(of: patchedFile),
                  newSHA == remoteSHA else { return false }
            try fm.removeItem(at: localModelFile)
            try fm.moveItem(at: patchedFile, to: localModelFile)
            let licURL = modelDir.appendingPathComponent("LICENSE.txt")
            if let licTxt = try? String(contentsOf: licURL, encoding: .utf8) {
                let updatedLic = licTxt.replacingOccurrences(of: currentSHA, with: remoteSHA)
                try? updatedLic.write(to: licURL, atomically: true, encoding: .utf8)
            }
            return true
        } catch {
            return false
        }
    }

    nonisolated func stageOldModel(id: String) -> (stagedURL: URL?, oldSHAs: [String]) {
        let fm = FileManager.default
        let modelsDir = fm.urls(for: .cachesDirectory, in: .userDomainMask).first!.appendingPathComponent("greycard/models", isDirectory: true)
        let targetDir = modelsDir.appendingPathComponent(id, isDirectory: true)
        guard fm.fileExists(atPath: targetDir.path) else { return (nil, []) }
        var oldSHAs: [String] = []
        if let txt = try? String(contentsOf: targetDir.appendingPathComponent("LICENSE.txt"), encoding: .utf8) {
            for line in txt.components(separatedBy: .newlines) {
                if let r = line.range(of: "sha256 ") { oldSHAs.append(String(line[r.upperBound...].prefix(64)).lowercased()) }
            }
        }
        let stagedDir = modelsDir.appendingPathComponent(".staging_\(id)", isDirectory: true)
        try? fm.removeItem(at: stagedDir)
        do { try fm.moveItem(at: targetDir, to: stagedDir); return (stagedDir, oldSHAs) } catch { return (nil, oldSHAs) }
    }

    nonisolated func finalizeUpdate(id: String, success: Bool, stagedURL: URL?, oldSHAs: [String]) {
        let fm = FileManager.default
        let modelsDir = fm.urls(for: .cachesDirectory, in: .userDomainMask).first!.appendingPathComponent("greycard/models", isDirectory: true)
        let targetDir = modelsDir.appendingPathComponent(id, isDirectory: true)
        if success {
            if let staged = stagedURL { try? fm.removeItem(at: staged) }
            let coremlDir = fm.urls(for: .cachesDirectory, in: .userDomainMask).first!.appendingPathComponent("greycard/coreml", isDirectory: true)
            if !oldSHAs.isEmpty, let items = try? fm.contentsOfDirectory(at: coremlDir, includingPropertiesForKeys: nil) {
                for item in items where oldSHAs.contains(where: { item.lastPathComponent.lowercased().contains($0) }) { try? fm.removeItem(at: item) }
            }
        } else if let staged = stagedURL, fm.fileExists(atPath: staged.path) {
            try? fm.removeItem(at: targetDir)
            try? fm.moveItem(at: staged, to: targetDir)
        }
    }
}
