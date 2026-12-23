import Foundation

enum BundledExifTool {
    /// Resolves the bundled ExifTool executable inside Contents/Resources/ExifTool/exiftool,
    /// falling back to system/Homebrew installs during local development if needed.
    static var executableURL: URL? {
        if let bundled = Bundle.main.resourceURL?
            .appendingPathComponent("ExifTool/exiftool"),
           FileManager.default.isExecutableFile(atPath: bundled.path) {
            return bundled
        }
        for fallback in ["/opt/homebrew/bin/exiftool", "/usr/local/bin/exiftool"] {
            if FileManager.default.isExecutableFile(atPath: fallback) {
                return URL(fileURLWithPath: fallback)
            }
        }
        return nil
    }

    /// Runs ExifTool asynchronously with the given arguments and returns stdout.
    @discardableResult
    static func run(arguments: [String]) async throws -> String {
        guard let toolURL = executableURL else {
            throw NSError(
                domain: "BundledExifTool",
                code: 404,
                userInfo: [NSLocalizedDescriptionKey: "ExifTool binary not found in bundle or system paths."]
            )
        }

        return try await withCheckedThrowingContinuation { continuation in
            DispatchQueue.global(qos: .userInitiated).async {
                let process = Process()
                process.executableURL = URL(fileURLWithPath: "/usr/bin/perl")
                process.arguments = [toolURL.path] + arguments
                var env = ProcessInfo.processInfo.environment
                let libDir = toolURL.deletingLastPathComponent().appendingPathComponent("lib").path
                if FileManager.default.fileExists(atPath: libDir) {
                    env["PERL5LIB"] = [libDir, env["PERL5LIB"]].compactMap { $0 }.joined(separator: ":")
                }
                process.environment = env

                let outPipe = Pipe()
                let errPipe = Pipe()
                process.standardOutput = outPipe
                process.standardError = errPipe

                do {
                    try process.run()
                    var outData = Data()
                    var errData = Data()
                    let group = DispatchGroup()
                    group.enter()
                    DispatchQueue.global(qos: .utility).async {
                        outData = outPipe.fileHandleForReading.readDataToEndOfFile()
                        group.leave()
                    }
                    group.enter()
                    DispatchQueue.global(qos: .utility).async {
                        errData = errPipe.fileHandleForReading.readDataToEndOfFile()
                        group.leave()
                    }
                    process.waitUntilExit()
                    group.wait()
                    let output = String(data: outData, encoding: .utf8) ?? ""

                    if process.terminationStatus == 0 {
                        continuation.resume(returning: output)
                    } else {
                        let errMsg = String(data: errData, encoding: .utf8) ?? "Unknown ExifTool error"
                        continuation.resume(throwing: NSError(
                            domain: "BundledExifTool",
                            code: Int(process.terminationStatus),
                            userInfo: [NSLocalizedDescriptionKey: errMsg]
                        ))
                    }
                } catch {
                    continuation.resume(throwing: error)
                }
            }
        }
    }

    /// Reads all metadata tags as a JSON dictionary for a given image or RAW file URL.
    static func readMetadataJSON(for fileURL: URL) async throws -> [String: Any] {
        let jsonStr = try await run(arguments: ["-j", "-n", fileURL.path])
        guard let data = jsonStr.data(using: .utf8),
              let array = try JSONSerialization.jsonObject(with: data) as? [[String: Any]],
              let first = array.first else {
            return [:]
        }
        return first
    }
}
