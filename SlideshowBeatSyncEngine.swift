import Foundation
import AVFoundation
import Accelerate

enum SlideshowBeatSyncEngine {
    /// Detects musical beat/bar timestamps (in seconds) from any audio file using AVAudioFile + vDSP energy onset analysis.
    static func detectBeatTimestamps(from url: URL, minSlideGap: Double = 2.0) -> [Double] {
        guard let file = try? AVAudioFile(forReading: url) else { return [] }
        let format = file.processingFormat
        let sr = format.sampleRate
        guard sr > 0 else { return [] }

        let hopSize = Int(sr * 0.05) // 50 ms energy windows
        guard hopSize > 0,
              let buf = AVAudioPCMBuffer(pcmFormat: format, frameCapacity: AVAudioFrameCount(hopSize)) else { return [] }

        var energies: [Float] = []
        energies.reserveCapacity(Int(file.length) / hopSize + 1)

        while file.framePosition < file.length {
            buf.frameLength = 0
            do {
                try file.read(into: buf, frameCount: AVAudioFrameCount(hopSize))
            } catch { break }
            let n = Int(buf.frameLength)
            if n == 0 { break }
            if let ch0 = buf.floatChannelData?[0] {
                var rms: Float = 0
                vDSP_rmsqv(ch0, 1, &rms, vDSP_Length(n))
                energies.append(rms)
            }
        }
        guard energies.count > 8 else { return [] }

        // Compute positive onset flux (energy increases)
        var flux = [Float](repeating: 0, count: energies.count)
        for i in 1..<energies.count {
            flux[i] = max(0, energies[i] - energies[i - 1])
        }

        // Adaptive local threshold over 1.5s window (30 hops)
        let win = 30
        var beats: [Double] = [0.0]
        var lastBeatTime = 0.0

        for i in 2..<flux.count {
            let lo = max(0, i - win)
            let hi = min(flux.count - 1, i + win)
            var sum: Float = 0
            for j in lo...hi { sum += flux[j] }
            let mean = sum / Float(hi - lo + 1)
            let t = Double(i) * 0.05
            if flux[i] > mean * 1.65 && flux[i] >= flux[i - 1] && (t - lastBeatTime) >= minSlideGap {
                beats.append(t)
                lastBeatTime = t
            }
        }
        return beats
    }
}
