import SwiftUI
import Combine
import Photos
import AVFoundation
import CoreImage
import UniformTypeIdentifiers
import AppKit

enum PhotoCommanderSlideshowTheme: String, CaseIterable, Identifiable {
    case classic = "Classic PhotoCommander"
    case kenBurns = "Ken Burns"
    case reflections = "Reflections"
    case scrapbook = "Scrapbook Film"
    case gallery = "Minimal Gallery"
    case collage = "Origami Collage"
    case filmStrip = "35mm Film Strip"
    case magazine = "Editorial Magazine"
    case parallax = "3D Parallax Depth"
    var id: String { rawValue }
    var icon: String {
        switch self {
        case .classic: return "play.rectangle.fill"
        case .kenBurns: return "arrow.up.left.and.arrow.down.right"
        case .reflections: return "sparkles.rectangle.stack"
        case .scrapbook: return "photo.on.rectangle.angled"
        case .gallery: return "rectangle.inset.filled"
        case .collage: return "rectangle.split.2x2"
        case .filmStrip: return "film"
        case .magazine: return "newspaper"
        case .parallax: return "square.3.layers.3d"
        }
    }
}

enum PhotoCommanderSlideTransition: String, CaseIterable, Identifiable {
    case dissolve = "Cross Dissolve"
    case push = "Push Left"
    case slideOver = "Slide Over"
    case zoom = "Zoom In"
    case blurFade = "Blur Fade"
    case cube = "3D Flip"
    case wipe = "Wipe"
    case cut = "Cut"
    var id: String { rawValue }
}

enum BuiltInSoundtrack: String, CaseIterable, Identifiable {
    case none = "No Music"
    case pianoPad = "Piano & Warm Pad"
    case acousticArp = "Acoustic Arpeggio"
    case cinematic = "Cinematic Horizon"
    case customFile = "Custom Audio File…"
    var id: String { rawValue }
}

@MainActor
final class SlideshowAudioEngine: NSObject, ObservableObject, @preconcurrency AVAudioPlayerDelegate {
    @Published var selectedTrack: BuiltInSoundtrack = .pianoPad
    @Published var customAudioURL: URL? = nil
    @Published var volume: Float = 0.75 {
        didSet { player?.volume = isMuted ? 0 : volume }
    }
    @Published var isMuted: Bool = false {
        didSet { player?.volume = isMuted ? 0 : volume }
    }
    @Published var loopAudio: Bool = true {
        didSet { player?.numberOfLoops = loopAudio ? -1 : 0 }
    }
    var onTrackFinished: (() -> Void)? = nil
    private var player: AVAudioPlayer?
    nonisolated(unsafe) private static var synthCache: [BuiltInSoundtrack: URL] = [:]

    nonisolated func audioPlayerDidFinishPlaying(_ player: AVAudioPlayer, successfully flag: Bool) {
        Task { @MainActor [weak self] in
            guard let self, !self.loopAudio else { return }
            self.onTrackFinished?()
        }
    }

    func currentAudioURL() -> URL? {
        switch selectedTrack {
        case .none: return nil
        case .customFile: return customAudioURL
        default: return Self.ensureSynthesizedTrack(selectedTrack)
        }
    }

    func startPlayback() {
        stopPlayback()
        let track = selectedTrack
        let customURL = customAudioURL
        let shouldLoop = loopAudio
        let targetVol = isMuted ? 0 : volume
        guard track != .none else { return }
        DispatchQueue.global(qos: .userInitiated).async {
            let url = (track == .customFile) ? customURL : Self.ensureSynthesizedTrack(track)
            guard let url else { return }
            DispatchQueue.main.async { [weak self] in
                guard let self, self.selectedTrack == track else { return }
                do {
                    let p = try AVAudioPlayer(contentsOf: url)
                    p.delegate = self
                    p.numberOfLoops = shouldLoop ? -1 : 0
                    p.volume = self.isMuted ? 0 : targetVol
                    p.prepareToPlay()
                    p.play()
                    self.player = p
                } catch {
                    print("Slideshow audio error: \(error)")
                }
            }
        }
    }

    func setPaused(_ paused: Bool) {
        if paused { player?.pause() }
        else if player != nil { player?.play() }
        else { startPlayback() }
    }

    var currentPlaybackTime: Double {
        player?.currentTime ?? 0.0
    }

    var trackDuration: Double {
        player?.duration ?? 24.0
    }

    func stopPlayback() {
        player?.stop()
        player = nil
    }

    func pickCustomAudioFile() {
        let panel = NSOpenPanel()
        panel.allowedContentTypes = [.audio, .mp3, .wav, .mpeg4Audio, .aiff]
        panel.allowsMultipleSelection = false
        panel.canChooseDirectories = false
        panel.prompt = "Select Soundtrack"
        if panel.runModal() == .OK, let url = panel.url {
            customAudioURL = url
            selectedTrack = .customFile
            startPlayback()
        }
    }

    nonisolated static func ensureSynthesizedTrack(_ track: BuiltInSoundtrack) -> URL? {
        if let cached = synthCache[track], FileManager.default.fileExists(atPath: cached.path) {
            return cached
        }
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent("PhotoCommanderSoundtracks", isDirectory: true)
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        let fileURL = dir.appendingPathComponent("\(track.rawValue.replacingOccurrences(of: " ", with: "_")).wav")
        if FileManager.default.fileExists(atPath: fileURL.path) {
            synthCache[track] = fileURL
            return fileURL
        }
        let sampleRate = 44100
        let durationSec = 24
        let totalSamples = sampleRate * durationSec
        var pcm = [Int16](repeating: 0, count: totalSamples * 2)

        let chords: [[Double]]
        switch track {
        case .pianoPad:
            chords = [
                [261.63, 329.63, 392.00, 493.88],
                [220.00, 261.63, 329.63, 392.00],
                [174.61, 220.00, 261.63, 349.23],
                [196.00, 246.94, 293.66, 392.00]
            ]
        case .acousticArp:
            chords = [
                [293.66, 369.99, 440.00, 587.33],
                [246.94, 293.66, 369.99, 440.00],
                [196.00, 246.94, 293.66, 392.00],
                [220.00, 277.18, 329.63, 440.00]
            ]
        default:
            chords = [
                [130.81, 196.00, 261.63, 311.13],
                [103.83, 155.56, 207.65, 261.63],
                [116.54, 174.61, 233.08, 293.66],
                [98.00, 146.83, 196.00, 246.94]
            ]
        }

        let barSamples = totalSamples / 8
        for i in 0..<totalSamples {
            let t = Double(i) / Double(sampleRate)
            let barIdx = (i / barSamples) % chords.count
            let barPos = Double(i % barSamples) / Double(barSamples)
            let chord = chords[barIdx]
            var left = 0.0
            var right = 0.0

            // Warm pad with slow breathing LFO
            let padEnv = sin(min(1.0, barPos * 4.0) * .pi * 0.5) * sin(min(1.0, (1.0 - barPos) * 4.0) * .pi * 0.5)
            for (nIdx, freq) in chord.enumerated() {
                let detune = (nIdx % 2 == 0) ? 1.0015 : 0.9985
                let s1 = sin(2.0 * .pi * freq * t)
                let s2 = sin(2.0 * .pi * freq * detune * t)
                left += (s1 * 0.7 + s2 * 0.3) * 0.11 * padEnv
                right += (s1 * 0.3 + s2 * 0.7) * 0.11 * padEnv
            }

            // Gentle plucked melody / arpeggio notes
            let stepCount = track == .acousticArp ? 8 : 4
            let stepSamples = barSamples / stepCount
            let stepIdx = (i % barSamples) / stepSamples
            let stepPos = Double((i % barSamples) % stepSamples) / Double(stepSamples)
            let noteFreq = chord[stepIdx % chord.count] * (track == .cinematic ? 2.0 : 1.0)
            let pluckEnv = exp(-stepPos * 5.5) * min(1.0, stepPos * 45.0)
            let bell = (sin(2.0 * .pi * noteFreq * t) + 0.35 * sin(4.0 * .pi * noteFreq * t)) * pluckEnv * 0.18
            let pan = 0.5 + 0.25 * sin(Double(stepIdx) * 1.3)
            left += bell * (1.0 - pan)
            right += bell * pan

            // Loop boundary cross-smooth
            let edgeFade = min(1.0, min(t * 2.0, (Double(durationSec) - t) * 2.0))
            let lClamped = max(-0.95, min(0.95, left * edgeFade))
            let rClamped = max(-0.95, min(0.95, right * edgeFade))
            pcm[i * 2] = Int16(lClamped * 32000.0)
            pcm[i * 2 + 1] = Int16(rClamped * 32000.0)
        }

        var data = Data()
        let byteRate = UInt32(sampleRate * 4)
        let dataSize = UInt32(pcm.count * 2)
        let chunkSize = 36 + dataSize
        data.append(contentsOf: "RIFF".utf8)
        withUnsafeBytes(of: chunkSize.littleEndian) { data.append(contentsOf: $0) }
        data.append(contentsOf: "WAVEfmt ".utf8)
        let fmtLen: UInt32 = 16
        let audioFmt: UInt16 = 1
        let numChannels: UInt16 = 2
        let sr: UInt32 = UInt32(sampleRate)
        let blockAlign: UInt16 = 4
        let bitsPerSample: UInt16 = 16
        withUnsafeBytes(of: fmtLen.littleEndian) { data.append(contentsOf: $0) }
        withUnsafeBytes(of: audioFmt.littleEndian) { data.append(contentsOf: $0) }
        withUnsafeBytes(of: numChannels.littleEndian) { data.append(contentsOf: $0) }
        withUnsafeBytes(of: sr.littleEndian) { data.append(contentsOf: $0) }
        withUnsafeBytes(of: byteRate.littleEndian) { data.append(contentsOf: $0) }
        withUnsafeBytes(of: blockAlign.littleEndian) { data.append(contentsOf: $0) }
        withUnsafeBytes(of: bitsPerSample.littleEndian) { data.append(contentsOf: $0) }
        data.append(contentsOf: "data".utf8)
        withUnsafeBytes(of: dataSize.littleEndian) { data.append(contentsOf: $0) }
        pcm.withUnsafeBufferPointer { buf in
            data.append(UnsafeBufferPointer(start: UnsafeRawPointer(buf.baseAddress!).assumingMemoryBound(to: UInt8.self), count: Int(dataSize)))
        }
        try? data.write(to: fileURL)
        synthCache[track] = fileURL
        return fileURL
    }
}

struct PhotoCommanderSlideshowStudioView: View {
    @ObservedObject var store: LibraryStore
    @State var slides: [PHAsset]
    let showTitle: String
    var savedProject: SavedSlideshowProject? = nil
    var parentFolderID: String? = nil
    var onClose: () -> Void
    @State private var activeProjectID: String = ""
    @State private var savedBannerText: String? = nil

    @StateObject private var audio = SlideshowAudioEngine()
    @State private var currentIndex: Int = 0
    @State private var isPlaying: Bool = true
    @State private var theme: PhotoCommanderSlideshowTheme = .kenBurns
    @State private var transitionStyle: PhotoCommanderSlideTransition = .dissolve
    @State private var slideDuration: Double = 4.0
    @State private var kenBurnsEnabled: Bool = true
    @State private var showCaptions: Bool = false
    @State private var showFilmstripBar: Bool = true
    @State private var loopSlideshow: Bool = true
    @State private var beatSyncEnabled: Bool = false
    @State private var matchMusicEnabled: Bool = false
    @State private var beatTimestamps: [Double] = []
    @State private var beatEnergies: [Double] = []
    @State private var lastBeatIndexTriggered: Int = -1

    @State private var currentImage: NSImage? = nil
    // Bounded cache: 2200px full slides accumulated forever with the old [String: NSImage].
    @State private var imageCache: NSCache<NSString, NSImage> = {
        let c = NSCache<NSString, NSImage>()
        c.countLimit = 30
        c.totalCostLimit = 120 * 1024 * 1024
        return c
    }()

    private func cachedSlide(_ id: String) -> NSImage? { imageCache.object(forKey: id as NSString) }
    private func cacheSlide(_ img: NSImage, _ id: String) {
        imageCache.setObject(img, forKey: id as NSString, cost: Int(img.size.width * img.size.height) * 4)
    }
    @State private var kbScale: CGFloat = 1.0
    @State private var kbOffset: CGSize = .zero
    @State private var hudVisible: Bool = true
    @State private var isFullScreenStage: Bool = false
    @State private var lastMouseMove: Date = Date()
    @State private var showInspectorDrawer: Bool = false
    @State private var isExportingVideo: Bool = false
    @State private var exportProgress: Double = 0.0
    @State private var exportStatus: String? = nil
    @State private var exportTask: Task<Void, Never>? = nil

    private let tickTimer = Timer.publish(every: 0.25, on: .main, in: .common).autoconnect()
    @State private var slideElapsed: Double = 0.0

    var currentAsset: PHAsset? {
        guard !slides.isEmpty, currentIndex >= 0, currentIndex < slides.count else { return nil }
        return slides[currentIndex]
    }

    var body: some View {
        ZStack {
            stageBackground.ignoresSafeArea()
            if let img = currentImage {
                slideStage(img: img)
                    .id("\(currentIndex)-\(transitionStyle.rawValue)-\(theme.rawValue)")
                    .transition(activeSwiftUITransition)
            } else {
                VStack(spacing: 12) {
                    ProgressView().tint(theme == .gallery ? .black : .white)
                    Text(L("Loading Slide…")).font(.system(size: 13, weight: .medium))
                        .foregroundColor(theme == .gallery ? .black.opacity(0.7) : .white.opacity(0.75))
                }
            }
            if showCaptions, let asset = currentAsset {
                captionOverlay(for: asset).allowsHitTesting(false)
            }
            if hudVisible || showInspectorDrawer || isExportingVideo {
                VStack(spacing: 0) {
                    topControlBar
                    Spacer()
                    if showFilmstripBar && slides.count > 1 { bottomSlideStrip }
                    transportDock
                }
                .transition(.opacity.animation(.easeInOut(duration: 0.2)))
            }
            if showInspectorDrawer {
                HStack {
                    Spacer()
                    settingsDrawer.padding(.trailing, 18).padding(.vertical, 68)
                }
                .transition(.move(edge: .trailing).combined(with: .opacity))
            }
            if isExportingVideo { exportOverlay }
        }
        .onAppear {
            if let p = savedProject {
                activeProjectID = p.id
                if let t = PhotoCommanderSlideshowTheme(rawValue: p.themeRaw) { theme = t }
                if let tr = PhotoCommanderSlideTransition(rawValue: p.transitionRaw) { transitionStyle = tr }
                slideDuration = p.slideDuration
                kenBurnsEnabled = p.kenBurnsEnabled
                showCaptions = p.showCaptions
                if let st = BuiltInSoundtrack(rawValue: p.soundtrackRaw) { audio.selectedTrack = st }
                if !p.customAudioPath.isEmpty { audio.customAudioURL = URL(fileURLWithPath: p.customAudioPath) }
                matchMusicEnabled = p.matchMusicEnabled
                if matchMusicEnabled { beatSyncEnabled = true; loopSlideshow = false; audio.loopAudio = false }
            } else if activeProjectID.isEmpty {
                activeProjectID = "SLIDESHOW_" + UUID().uuidString
            }
            audio.onTrackFinished = { if matchMusicEnabled { isPlaying = false } }
            loadSlide(at: 0, animateKB: true)
            audio.startPlayback()
            if matchMusicEnabled || beatSyncEnabled { refreshBeatTimestamps() }
        }
        .onDisappear { audio.stopPlayback() }
        .onContinuousHover { phase in
            if case .active = phase {
                lastMouseMove = Date()
                if !hudVisible { withAnimation(.easeInOut(duration: 0.2)) { hudVisible = true } }
            }
        }
        .onReceive(tickTimer) { _ in
            if isPlaying && !isExportingVideo && !slides.isEmpty {
                if (matchMusicEnabled || beatSyncEnabled) && audio.selectedTrack != .none {
                    if !beatTimestamps.isEmpty {
                        let t = audio.currentPlaybackTime
                        if let bIdx = beatTimestamps.lastIndex(where: { $0 <= t }), bIdx != lastBeatIndexTriggered {
                            lastBeatIndexTriggered = bIdx
                            if matchMusicEnabled { applyMusicMatchedStyle(step: bIdx, energy: bIdx < beatEnergies.count ? beatEnergies[bIdx] : 0.5) }
                            slideElapsed = 0
                            advanceSlide(by: 1)
                        }
                    }
                } else {
                    slideElapsed += 0.25
                    if slideElapsed >= slideDuration { slideElapsed = 0; advanceSlide(by: 1) }
                }
            }
            if isPlaying && !showInspectorDrawer && hudVisible && Date().timeIntervalSince(lastMouseMove) > 3.2 {
                withAnimation(.easeOut(duration: 0.35)) { hudVisible = false }
            }
        }
        .onChange(of: matchMusicEnabled) { _, enabled in
            if enabled {
                beatSyncEnabled = true
                loopSlideshow = false
                audio.loopAudio = false
                slideElapsed = 0
                lastBeatIndexTriggered = -1
                loadSlide(at: 0, animateKB: true)
                audio.startPlayback()
                refreshBeatTimestamps()
            } else {
                audio.loopAudio = true
            }
        }
        .onChange(of: beatSyncEnabled) { _, enabled in
            if enabled { refreshBeatTimestamps() }
        }
        .onChange(of: audio.selectedTrack) { _, _ in
            if matchMusicEnabled {
                slideElapsed = 0
                lastBeatIndexTriggered = -1
                loadSlide(at: 0, animateKB: true)
            }
            if matchMusicEnabled || beatSyncEnabled { refreshBeatTimestamps() }
        }
        .onChange(of: audio.customAudioURL) { _, _ in
            if matchMusicEnabled {
                slideElapsed = 0
                lastBeatIndexTriggered = -1
                loadSlide(at: 0, animateKB: true)
            }
            if matchMusicEnabled || beatSyncEnabled { refreshBeatTimestamps() }
        }
        .background(SlideshowKeyCatcher(
            onSpace: { togglePlayPause() },
            onLeft: { slideElapsed = 0; advanceSlide(by: -1) },
            onRight: { slideElapsed = 0; advanceSlide(by: 1) },
            onEscape: {
                if isFullScreenStage { toggleSlideshowFullScreen() }
                else { audio.stopPlayback(); onClose() }
            },
            onMute: { audio.isMuted.toggle() },
            onFullScreen: { toggleSlideshowFullScreen() }
        ))
    }

    @ViewBuilder
    private var stageBackground: some View {
        switch theme {
        case .classic, .kenBurns: Color.black
        case .reflections:
            ZStack {
                Color.black
                if let img = currentImage { Image(nsImage: img).resizable().scaledToFill().blur(radius: 75).opacity(0.32) }
                LinearGradient(colors: [.black.opacity(0.6), .clear, Color(white: 0.08)], startPoint: .top, endPoint: .bottom)
            }
        case .scrapbook, .filmStrip:
            LinearGradient(colors: [Color(red: 0.13, green: 0.11, blue: 0.09), Color(red: 0.06, green: 0.05, blue: 0.05)], startPoint: .topLeading, endPoint: .bottomTrailing)
        case .gallery, .collage: Color(red: 0.95, green: 0.95, blue: 0.94)
        case .magazine: Color(red: 0.08, green: 0.08, blue: 0.09)
        case .parallax:
            ZStack {
                Color.black
                if let img = currentImage {
                    Image(nsImage: img).resizable().scaledToFill()
                        .scaleEffect(1.25 - (kbScale - 1.0) * 0.8)
                        .offset(x: -kbOffset.width * 1.4, y: -kbOffset.height * 1.4)
                        .blur(radius: 38).opacity(0.45)
                }
            }
        }
    }

    @ViewBuilder
    private func slideStage(img: NSImage) -> some View {
        GeometryReader { geo in
            let w = geo.size.width
            let h = geo.size.height
            ZStack {
                switch theme {
                case .classic:
                    Image(nsImage: img).resizable().scaledToFit()
                        .scaleEffect(kenBurnsEnabled ? kbScale : 1.0)
                        .offset(kenBurnsEnabled ? kbOffset : .zero)
                        .frame(maxWidth: w - 48, maxHeight: h - 48)
                        .shadow(color: .black.opacity(0.75), radius: 24, y: 10)
                case .kenBurns:
                    Image(nsImage: img).resizable().scaledToFit()
                        .scaleEffect(kbScale).offset(kbOffset)
                        .frame(maxWidth: w, maxHeight: h)
                case .reflections:
                    VStack(spacing: 6) {
                        Image(nsImage: img).resizable().scaledToFit()
                            .scaleEffect(kenBurnsEnabled ? kbScale : 1.0)
                            .offset(kenBurnsEnabled ? kbOffset : .zero)
                            .frame(maxWidth: w * 0.78, maxHeight: h * 0.64)
                            .clipShape(RoundedRectangle(cornerRadius: 8, style: .continuous))
                            .overlay(RoundedRectangle(cornerRadius: 8, style: .continuous).stroke(Color.white.opacity(0.18), lineWidth: 1))
                            .shadow(color: .black.opacity(0.8), radius: 28, y: 14)
                        Image(nsImage: img).resizable().scaledToFit()
                            .scaleEffect(x: 1.0, y: -1.0)
                            .frame(maxWidth: w * 0.78, maxHeight: h * 0.18, alignment: .top).clipped()
                            .mask(LinearGradient(colors: [.white.opacity(0.32), .clear], startPoint: .top, endPoint: .bottom))
                            .blur(radius: 1.5)
                    }
                case .scrapbook:
                    let tilt = Double((currentIndex % 3) - 1) * 1.6
                    Image(nsImage: img).resizable().scaledToFit()
                        .scaleEffect(kenBurnsEnabled ? kbScale : 1.0)
                        .frame(maxWidth: w * 0.76, maxHeight: h * 0.72)
                        .padding(14).padding(.bottom, 22)
                        .background(Color(red: 0.97, green: 0.95, blue: 0.91))
                        .cornerRadius(3)
                        .shadow(color: .black.opacity(0.75), radius: 26, y: 12)
                        .rotationEffect(.degrees(tilt))
                case .gallery:
                    Image(nsImage: img).resizable().scaledToFit()
                        .scaleEffect(kenBurnsEnabled ? kbScale : 1.0)
                        .frame(maxWidth: w * 0.78, maxHeight: h * 0.72)
                        .padding(22).background(Color.white)
                        .overlay(Rectangle().stroke(Color.black.opacity(0.12), lineWidth: 1))
                        .shadow(color: .black.opacity(0.16), radius: 24, y: 10)
                case .collage:
                    let nextImg = (currentIndex + 1 < slides.count) ? cachedSlide(slides[currentIndex + 1].localIdentifier) : nil
                    HStack(spacing: 14) {
                        Image(nsImage: img).resizable().scaledToFill()
                            .scaleEffect(kenBurnsEnabled ? kbScale : 1.0)
                            .frame(width: nextImg != nil ? w * 0.46 : w * 0.78, height: h * 0.74)
                            .clipped()
                            .background(Color.white)
                            .cornerRadius(6)
                            .shadow(color: .black.opacity(0.16), radius: 16, y: 6)
                        if let nextImg {
                            Image(nsImage: nextImg).resizable().scaledToFill()
                                .scaleEffect(kenBurnsEnabled ? (2.1 - kbScale) : 1.0)
                                .frame(width: w * 0.34, height: h * 0.74)
                                .clipped()
                                .background(Color.white)
                                .cornerRadius(6)
                                .shadow(color: .black.opacity(0.16), radius: 16, y: 6)
                        }
                    }
                case .filmStrip:
                    VStack(spacing: 8) {
                        HStack(spacing: 18) {
                            ForEach(0..<16, id: \.self) { _ in
                                RoundedRectangle(cornerRadius: 2).fill(Color.white.opacity(0.22)).frame(width: 14, height: 10)
                            }
                        }
                        Image(nsImage: img).resizable().scaledToFit()
                            .scaleEffect(kenBurnsEnabled ? kbScale : 1.0)
                            .frame(maxWidth: w * 0.76, maxHeight: h * 0.66)
                            .border(Color.white.opacity(0.15), width: 1)
                        HStack {
                            Text(String(format: "KODAK 5219  •  FRAME %02dA", currentIndex + 1))
                                .font(.system(size: 10, weight: .bold, design: .monospaced))
                                .foregroundColor(.orange.opacity(0.85))
                            Spacer()
                            HStack(spacing: 18) {
                                ForEach(0..<10, id: \.self) { _ in
                                    RoundedRectangle(cornerRadius: 2).fill(Color.white.opacity(0.22)).frame(width: 14, height: 10)
                                }
                            }
                        }.frame(width: w * 0.76)
                    }
                    .padding(.vertical, 14).padding(.horizontal, 18)
                    .background(Color.black, in: RoundedRectangle(cornerRadius: 8))
                    .shadow(color: .black.opacity(0.8), radius: 24, y: 10)
                case .magazine:
                    HStack(spacing: 24) {
                        Image(nsImage: img).resizable().scaledToFit()
                            .scaleEffect(kenBurnsEnabled ? kbScale : 1.0)
                            .frame(maxWidth: w * 0.62, maxHeight: h * 0.76)
                            .shadow(color: .black.opacity(0.75), radius: 24, y: 10)
                        VStack(alignment: .leading, spacing: 10) {
                            Text("ISSUE \(String(format: "%02d", currentIndex + 1))")
                                .font(.system(size: 10, weight: .bold, design: .monospaced))
                                .foregroundColor(.orange)
                            Text(showTitle)
                                .font(.system(size: 24, weight: .bold, design: .serif))
                                .foregroundColor(.white)
                            if let a = currentAsset {
                                Text(store.customDisplayName(for: a))
                                    .font(.system(size: 12))
                                    .foregroundColor(.white.opacity(0.7))
                            }
                            Divider().background(Color.white.opacity(0.2)).frame(width: 60)
                        }
                        .frame(width: w * 0.24, alignment: .leading)
                    }
                case .parallax:
                    Image(nsImage: img).resizable().scaledToFit()
                        .scaleEffect(kenBurnsEnabled ? kbScale : 1.0)
                        .offset(kenBurnsEnabled ? kbOffset : .zero)
                        .frame(maxWidth: w * 0.80, maxHeight: h * 0.76)
                        .clipShape(RoundedRectangle(cornerRadius: 12, style: .continuous))
                        .overlay(RoundedRectangle(cornerRadius: 12, style: .continuous).stroke(Color.white.opacity(0.22), lineWidth: 1))
                        .shadow(color: .black.opacity(0.85), radius: 32, y: 16)
                }
            }
            .frame(width: w, height: h)
        }
    }

    private var activeSwiftUITransition: AnyTransition {
        switch transitionStyle {
        case .dissolve: return .opacity.animation(.easeInOut(duration: 0.75))
        case .push: return .asymmetric(insertion: .move(edge: .trailing), removal: .move(edge: .leading)).animation(.easeInOut(duration: 0.65))
        case .slideOver: return .asymmetric(insertion: .move(edge: .trailing), removal: .opacity).animation(.easeOut(duration: 0.65))
        case .zoom: return .asymmetric(insertion: .scale(scale: 1.15).combined(with: .opacity), removal: .scale(scale: 0.9).combined(with: .opacity)).animation(.easeInOut(duration: 0.7))
        case .blurFade: return .opacity.combined(with: .scale(scale: 1.03)).animation(.easeInOut(duration: 0.8))
        case .cube: return .asymmetric(insertion: .move(edge: .trailing).combined(with: .scale(scale: 0.92)), removal: .move(edge: .leading).combined(with: .scale(scale: 0.92))).animation(.easeInOut(duration: 0.65))
        case .wipe: return .asymmetric(insertion: .move(edge: .bottom).combined(with: .opacity), removal: .opacity).animation(.easeInOut(duration: 0.6))
        case .cut: return .identity
        }
    }

    @ViewBuilder
    private func captionOverlay(for asset: PHAsset) -> some View {
        let isLight = (theme == .gallery || theme == .collage)
        let titleText = store.customDisplayName(for: asset)
        let dateStr: String = {
            guard let d = asset.creationDate else { return "" }
            let f = DateFormatter(); f.dateStyle = .medium; f.timeStyle = .short
            return f.string(from: d)
        }()
        VStack {
            Spacer()
            HStack {
                VStack(alignment: .leading, spacing: 3) {
                    if currentIndex == 0 && !showTitle.isEmpty {
                        Text(showTitle).font(.system(size: 22, weight: .bold)).foregroundColor(isLight ? .black : .white)
                    }
                    if !titleText.contains("-") || titleText.count < 32 {
                        Text(titleText).font(.system(size: 13, weight: .semibold)).foregroundColor(isLight ? .black.opacity(0.85) : .white.opacity(0.92))
                    }
                    if !dateStr.isEmpty {
                        Text(dateStr).font(.system(size: 11)).foregroundColor(isLight ? .black.opacity(0.55) : .white.opacity(0.65))
                    }
                }
                .padding(.horizontal, 14).padding(.vertical, 9)
                .background(isLight ? AnyShapeStyle(Color.white.opacity(0.82)) : AnyShapeStyle(.ultraThinMaterial))
                .clipShape(RoundedRectangle(cornerRadius: 10, style: .continuous))
                Spacer()
            }
            .padding(.leading, 24)
            .padding(.bottom, hudVisible ? 124 : 26)
        }
    }

    private var topControlBar: some View {
        HStack(spacing: 12) {
            Button(action: { audio.stopPlayback(); onClose() }) {
                HStack(spacing: 5) {
                    Image(systemName: "xmark")
                    Text(L("Exit Slideshow"))
                }
                .font(.system(size: 12, weight: .semibold)).foregroundColor(.white)
                .padding(.horizontal, 12).padding(.vertical, 7)
                .background(Color.black.opacity(0.65), in: Capsule())
                .overlay(Capsule().stroke(Color.white.opacity(0.18), lineWidth: 0.8))
            }.buttonStyle(.plain)

            Text("\(showTitle)  •  \(currentIndex + 1) / \(slides.count)")
                .font(.system(size: 12, weight: .semibold)).foregroundColor(.white)
                .padding(.horizontal, 12).padding(.vertical, 6)
                .background(Color.black.opacity(0.55), in: Capsule())

            if let banner = savedBannerText {
                Text(banner)
                    .font(.system(size: 11, weight: .bold))
                    .foregroundColor(.green)
                    .padding(.horizontal, 10).padding(.vertical, 5)
                    .background(Color.black.opacity(0.65), in: Capsule())
            }

            Spacer()

            Button(action: saveSlideshowProject) {
                Label("Save", systemImage: "checkmark.circle.fill")
                    .font(.system(size: 12, weight: .semibold)).foregroundColor(.black)
                    .padding(.horizontal, 12).padding(.vertical, 7)
                    .background(Color.orange, in: Capsule())
            }.buttonStyle(.plain)

            Button(action: saveSlideshowVideoToActiveAlbum) {
                Label("Save to Album", systemImage: "photo.badge.plus")
                    .font(.system(size: 12, weight: .semibold)).foregroundColor(.white)
                    .padding(.horizontal, 12).padding(.vertical, 7)
                    .background(Color.black.opacity(0.65), in: Capsule())
                    .overlay(Capsule().stroke(Color.white.opacity(0.18), lineWidth: 0.8))
            }.buttonStyle(.plain)

            Button(action: exportSlideshowMovie) {
                Label(L("Export .MP4"), systemImage: "film")
                    .font(.system(size: 12, weight: .semibold)).foregroundColor(.white)
                    .padding(.horizontal, 12).padding(.vertical, 7)
                    .background(Color.black.opacity(0.65), in: Capsule())
                    .overlay(Capsule().stroke(Color.white.opacity(0.18), lineWidth: 0.8))
            }.buttonStyle(.plain)

            Button(action: toggleSlideshowFullScreen) {
                Label(isFullScreenStage ? "Normal Screen" : "Full Screen", systemImage: isFullScreenStage ? "arrow.down.right.and.arrow.up.left" : "arrow.up.left.and.arrow.down.right")
                    .font(.system(size: 12, weight: .semibold))
                    .foregroundColor(isFullScreenStage ? .black : .white)
                    .padding(.horizontal, 12).padding(.vertical, 7)
                    .background(isFullScreenStage ? Color.orange : Color.black.opacity(0.65), in: Capsule())
                    .overlay(Capsule().stroke(Color.white.opacity(0.18), lineWidth: 0.8))
            }.buttonStyle(.plain)

            Button(action: { withAnimation(.spring(response: 0.28)) { showInspectorDrawer.toggle() } }) {
                Label(L("Theme & Music"), systemImage: "slider.horizontal.3")
                    .font(.system(size: 12, weight: .semibold))
                    .foregroundColor(showInspectorDrawer ? .black : .white)
                    .padding(.horizontal, 13).padding(.vertical, 7)
                    .background(showInspectorDrawer ? Color.orange : Color.black.opacity(0.65), in: Capsule())
                    .overlay(Capsule().stroke(Color.white.opacity(0.18), lineWidth: 0.8))
            }.buttonStyle(.plain)
        }
        .padding(.horizontal, 18).padding(.top, 14)
    }

    private var bottomSlideStrip: some View {
        ScrollViewReader { proxy in
            ScrollView(.horizontal, showsIndicators: false) {
                HStack(spacing: 6) {
                    ForEach(Array(slides.enumerated()), id: \.element.localIdentifier) { idx, asset in
                        ZStack(alignment: .bottomTrailing) {
                            if let thumb = cachedSlide(asset.localIdentifier) {
                                Image(nsImage: thumb).resizable().scaledToFill().frame(width: 58, height: 40).clipped()
                            } else {
                                Color.white.opacity(0.12).frame(width: 58, height: 40)
                            }
                            Text("\(idx + 1)").font(.system(size: 9, weight: .bold)).foregroundColor(.white)
                                .padding(.horizontal, 4).background(Color.black.opacity(0.65))
                        }
                        .cornerRadius(5)
                        .overlay(RoundedRectangle(cornerRadius: 5).stroke(idx == currentIndex ? Color.orange : Color.white.opacity(0.2), lineWidth: idx == currentIndex ? 2 : 0.7))
                        .id(idx)
                        .onTapGesture { slideElapsed = 0; loadSlide(at: idx, animateKB: true) }
                    }
                }
                .padding(.horizontal, 14).padding(.vertical, 6)
            }
            .background(Color.black.opacity(0.55))
            .onChange(of: currentIndex) { _, newIdx in withAnimation { proxy.scrollTo(newIdx, anchor: .center) } }
        }
    }

    private var transportDock: some View {
        HStack(spacing: 16) {
            Button(action: { slides.shuffle(); slideElapsed = 0; loadSlide(at: 0, animateKB: true) }) {
                Image(systemName: "shuffle").foregroundColor(.white.opacity(0.85))
            }.buttonStyle(.plain).help(L("Shuffle Slides"))

            Button(action: { slideElapsed = 0; advanceSlide(by: -1) }) {
                Image(systemName: "backward.end.fill").font(.system(size: 14)).foregroundColor(.white)
            }.buttonStyle(.plain).help(L("Previous Slide (←)"))

            Button(action: togglePlayPause) {
                Image(systemName: isPlaying ? "pause.fill" : "play.fill")
                    .font(.system(size: 16, weight: .bold)).foregroundColor(.black)
                    .frame(width: 36, height: 36).background(Color.white, in: Circle())
            }.buttonStyle(.plain).help(L("Play / Pause (Space)"))

            Button(action: { slideElapsed = 0; advanceSlide(by: 1) }) {
                Image(systemName: "forward.end.fill").font(.system(size: 14)).foregroundColor(.white)
            }.buttonStyle(.plain).help(L("Next Slide (→)"))

            Divider().frame(height: 18).background(Color.white.opacity(0.25))

            Button(action: { audio.isMuted.toggle() }) {
                Image(systemName: audio.isMuted || audio.selectedTrack == .none ? "speaker.slash.fill" : "speaker.wave.2.fill")
                    .foregroundColor(audio.isMuted || audio.selectedTrack == .none ? .white.opacity(0.5) : .orange)
            }.buttonStyle(.plain).help(L("Mute / Unmute (M)"))

            Menu {
                ForEach(BuiltInSoundtrack.allCases) { track in
                    Button(action: {
                        if track == .customFile { audio.pickCustomAudioFile() }
                        else { audio.selectedTrack = track; if isPlaying { audio.startPlayback() } }
                    }) {
                        HStack {
                            Text(track == .customFile ? (audio.customAudioURL.map { "Custom: \($0.lastPathComponent)" } ?? track.rawValue) : track.rawValue)
                            if audio.selectedTrack == track { Image(systemName: "checkmark") }
                        }
                    }
                }
            } label: {
                HStack(spacing: 4) {
                    Image(systemName: "music.note")
                    Text(audio.selectedTrack == .customFile ? (audio.customAudioURL?.lastPathComponent ?? "Custom Audio") : audio.selectedTrack.rawValue).lineLimit(1)
                }
                .font(.system(size: 11, weight: .medium)).foregroundColor(.white).frame(maxWidth: 140)
            }.menuStyle(.borderlessButton)

            Divider().frame(height: 18).background(Color.white.opacity(0.25))

            Button(action: toggleSlideshowFullScreen) {
                HStack(spacing: 4) {
                    Image(systemName: isFullScreenStage ? "arrow.down.right.and.arrow.up.left" : "arrow.up.left.and.arrow.down.right")
                    Text(isFullScreenStage ? "Normal Screen" : "Full Screen")
                }
                .font(.system(size: 11, weight: .semibold))
                .foregroundColor(isFullScreenStage ? .orange : .white)
            }.buttonStyle(.plain).help("Toggle Full Screen / Normal Screen (F)")
        }
        .padding(.horizontal, 18).padding(.vertical, 8)
        .background(Color(red: 0.14, green: 0.15, blue: 0.17).opacity(0.92), in: Capsule())
        .overlay(Capsule().stroke(Color.white.opacity(0.18), lineWidth: 0.8))
        .padding(.vertical, 12)
    }

    private var settingsDrawer: some View {
        VStack(alignment: .leading, spacing: 14) {
            HStack {
                Text(L("Slideshow Settings")).font(.system(size: 13, weight: .bold)).foregroundColor(.white)
                Spacer()
                Button(action: { withAnimation { showInspectorDrawer = false } }) {
                    Image(systemName: "xmark.circle.fill").foregroundColor(.white.opacity(0.6))
                }.buttonStyle(.plain)
            }
            Divider().background(Color.white.opacity(0.15))
            VStack(alignment: .leading, spacing: 6) {
                Text(L("THEME")).font(.system(size: 10, weight: .bold)).foregroundColor(.white.opacity(0.55))
                ForEach(PhotoCommanderSlideshowTheme.allCases) { t in
                    Button(action: { theme = t }) {
                        HStack {
                            Image(systemName: t.icon).frame(width: 18)
                            Text(t.rawValue).font(.system(size: 12))
                            Spacer()
                            if theme == t { Image(systemName: "checkmark").foregroundColor(.orange) }
                        }
                        .foregroundColor(.white).padding(.horizontal, 8).padding(.vertical, 5)
                        .background(theme == t ? Color.white.opacity(0.14) : Color.clear, in: RoundedRectangle(cornerRadius: 6))
                    }.buttonStyle(.plain)
                }
            }
            VStack(alignment: .leading, spacing: 6) {
                Text(L("TRANSITION")).font(.system(size: 10, weight: .bold)).foregroundColor(.white.opacity(0.55))
                Picker("", selection: $transitionStyle) {
                    ForEach(PhotoCommanderSlideTransition.allCases) { tr in Text(tr.rawValue).tag(tr) }
                }.labelsHidden().pickerStyle(.menu)
            }
            VStack(alignment: .leading, spacing: 4) {
                HStack {
                    Text(L("SLIDE DURATION")).font(.system(size: 10, weight: .bold)).foregroundColor(.white.opacity(0.55))
                    Spacer()
                    Text(String(format: "%.1fs", slideDuration)).font(.system(size: 11, weight: .semibold)).foregroundColor(.orange)
                }
                Slider(value: $slideDuration, in: 1.5...10.0, step: 0.5).tint(.orange)
            }
            Toggle(L("Ken Burns Pan & Zoom"), isOn: $kenBurnsEnabled).font(.system(size: 12)).foregroundColor(.white)
            Toggle(L("Show Title & Date Captions"), isOn: $showCaptions).font(.system(size: 12)).foregroundColor(.white)
            Toggle(L("Show Filmstrip Bar"), isOn: $showFilmstripBar).font(.system(size: 12)).foregroundColor(.white)
            Toggle(L("Loop Slideshow"), isOn: $loopSlideshow).font(.system(size: 12)).foregroundColor(.white)
            Divider().background(Color.white.opacity(0.15))
            VStack(alignment: .leading, spacing: 6) {
                Text(L("SOUNDTRACK")).font(.system(size: 10, weight: .bold)).foregroundColor(.white.opacity(0.55))
                HStack {
                    Image(systemName: "speaker.fill").font(.system(size: 10)).foregroundColor(.white.opacity(0.6))
                    Slider(value: $audio.volume, in: 0...1).tint(.orange)
                    Image(systemName: "speaker.wave.3.fill").font(.system(size: 10)).foregroundColor(.white.opacity(0.6))
                }
                Toggle("Match Music (Mix Themes & Stop at End)", isOn: $matchMusicEnabled)
                    .font(.system(size: 12, weight: .semibold)).foregroundColor(.orange).tint(.orange).disabled(audio.selectedTrack == .none)
                Toggle("Match Slides to Music Beat", isOn: $beatSyncEnabled)
                    .font(.system(size: 12)).foregroundColor(.white).tint(.orange).disabled(audio.selectedTrack == .none || matchMusicEnabled)
                if beatSyncEnabled && !beatTimestamps.isEmpty {
                    Text("Synced to \(beatTimestamps.count) musical beats")
                        .font(.system(size: 10.5))
                        .foregroundColor(.orange)
                }
                Button(action: { audio.pickCustomAudioFile() }) {
                    Label(L("Choose Music File (.mp3 / .m4a)…"), systemImage: "folder.badge.plus")
                        .font(.system(size: 11, weight: .semibold)).frame(maxWidth: .infinity).padding(.vertical, 6)
                        .background(Color.white.opacity(0.14), in: RoundedRectangle(cornerRadius: 6))
                }.buttonStyle(.plain).foregroundColor(.white)
            }
            Spacer()
        }
        .padding(14).frame(width: 270)
        .background(Color(red: 0.14, green: 0.15, blue: 0.17).opacity(0.95))
        .clipShape(RoundedRectangle(cornerRadius: 12, style: .continuous))
        .overlay(RoundedRectangle(cornerRadius: 12, style: .continuous).stroke(Color.white.opacity(0.18), lineWidth: 0.8))
    }

    private var exportOverlay: some View {
        ZStack {
            Color.black.opacity(0.75).ignoresSafeArea()
            VStack(spacing: 14) {
                ProgressView(value: exportProgress).progressViewStyle(.linear).tint(.orange).frame(width: 260)
                Text(exportStatus ?? L("Rendering 1080p Slideshow Movie…")).font(.system(size: 13, weight: .semibold)).foregroundColor(.white)
                Button("Cancel") {
                    exportTask?.cancel()
                    exportTask = nil
                    isExportingVideo = false
                }
                .buttonStyle(.borderedProminent)
                .tint(.red)
                .controlSize(.small)
                .keyboardShortcut(.cancelAction)
            }
            .padding(24)
            .background(Color(red: 0.15, green: 0.16, blue: 0.18), in: RoundedRectangle(cornerRadius: 14))
            .overlay(RoundedRectangle(cornerRadius: 14).stroke(Color.white.opacity(0.18), lineWidth: 1))
        }
    }

    private func saveSlideshowProject() {
        let proj = SavedSlideshowProject(
            id: activeProjectID.isEmpty ? ("SLIDESHOW_" + UUID().uuidString) : activeProjectID,
            title: showTitle,
            parentFolderID: savedProject?.parentFolderID ?? parentFolderID,
            assetIDs: slides.map(\.localIdentifier),
            themeRaw: theme.rawValue,
            transitionRaw: transitionStyle.rawValue,
            slideDuration: slideDuration,
            kenBurnsEnabled: kenBurnsEnabled,
            showCaptions: showCaptions,
            soundtrackRaw: audio.selectedTrack.rawValue,
            customAudioPath: audio.customAudioURL?.path ?? "",
            matchMusicEnabled: matchMusicEnabled,
            createdAt: savedProject?.createdAt ?? Date()
        )
        activeProjectID = proj.id
        SlideshowProjectStore.shared.upsert(proj)
        store.statusText = "Saved slideshow \"\(showTitle)\" ✓"
        savedBannerText = "Saved ✓"
        DispatchQueue.main.asyncAfter(deadline: .now() + 1.8) {
            savedBannerText = nil
        }
    }

    private func applyMusicMatchedStyle(step: Int, energy: Double) {
        let calmT: [PhotoCommanderSlideshowTheme] = [.kenBurns, .gallery, .classic]
        let midT: [PhotoCommanderSlideshowTheme] = [.reflections, .filmStrip, .magazine, .classic]
        let highT: [PhotoCommanderSlideshowTheme] = [.parallax, .collage, .scrapbook, .kenBurns]
        let calmTr: [PhotoCommanderSlideTransition] = [.dissolve, .blurFade]
        let midTr: [PhotoCommanderSlideTransition] = [.slideOver, .push, .wipe, .dissolve]
        let highTr: [PhotoCommanderSlideTransition] = [.zoom, .cube, .push]
        if energy < 0.36 {
            theme = calmT[step % calmT.count]; transitionStyle = calmTr[step % calmTr.count]; kenBurnsEnabled = true
        } else if energy < 0.68 {
            theme = midT[step % midT.count]; transitionStyle = midTr[step % midTr.count]; kenBurnsEnabled = (step % 2 == 0)
        } else {
            theme = highT[step % highT.count]; transitionStyle = highTr[step % highTr.count]; kenBurnsEnabled = true
        }
    }

    private func refreshBeatTimestamps() {
        lastBeatIndexTriggered = -1
        beatTimestamps = []
        let track = audio.selectedTrack, customURL = audio.customAudioURL
        let count = max(1, slides.count), isFullMatch = matchMusicEnabled
        let fallbackGap = max(1.5, min(6.0, slideDuration * 0.75))
        guard track != .none else { beatTimestamps = []; beatEnergies = []; return }
        DispatchQueue.global(qos: .userInitiated).async {
            let url = (track == .customFile) ? customURL : SlideshowAudioEngine.ensureSynthesizedTrack(track)
            guard let url else { return }
            let playerDur = (try? AVAudioPlayer(contentsOf: url))?.duration ?? 0.0
            let audioFile = try? AVAudioFile(forReading: url)
            let fileDur = audioFile.flatMap { $0.processingFormat.sampleRate > 0 ? Double($0.length) / $0.processingFormat.sampleRate : nil } ?? 24.0
            let totalSec = playerDur > 0.5 ? playerDur : fileDur
            let minGap = isFullMatch ? max(0.8, (totalSec / Double(count)) * 0.65) : fallbackGap
            let rawBeats = SlideshowBeatSyncEngine.detectBeatTimestamps(from: url, minSlideGap: minGap)
            var chosen = rawBeats
            if isFullMatch {
                if count <= 1 || totalSec <= 1.0 {
                    chosen = []
                } else {
                    var mapped: [Double] = []; let step = totalSec / Double(count)
                    for i in 1..<count {
                        let target = Double(i) * step
                        if let near = rawBeats.min(by: { abs($0 - target) < abs($1 - target) }), abs(near - target) < step * 0.45, (mapped.last.map { near > $0 + 0.5 } ?? true) {
                            mapped.append(near)
                        } else { mapped.append(target) }
                    }
                    chosen = mapped
                }
            }
            var energies: [Double] = []
            if !chosen.isEmpty, let file = try? AVAudioFile(forReading: url), file.processingFormat.sampleRate > 0 {
                let sr = file.processingFormat.sampleRate
                let totalFrames = Int(file.length)
                let windows = chosen.map { b -> (lo: Int, hi: Int) in
                    (max(0, Int((b - 0.25) * sr)), min(totalFrames, Int((b + 0.25) * sr)))
                }
                let maxHi = windows.map(\.hi).max() ?? 0
                let chunkSize: AVAudioFrameCount = 65_536
                if maxHi > 0, let buf = AVAudioPCMBuffer(pcmFormat: file.processingFormat, frameCapacity: chunkSize) {
                    var sums = [Double](repeating: 0.0, count: windows.count)
                    var counts = [Int](repeating: 0, count: windows.count)
                    var pos = 0
                    while pos < maxHi {
                        buf.frameLength = 0
                        if (try? file.read(into: buf, frameCount: chunkSize)) == nil || buf.frameLength == 0 { break }
                        let n = Int(buf.frameLength)
                        if let ch = buf.floatChannelData?[0] {
                            let cEnd = pos + n
                            for wi in 0..<windows.count {
                                let w = windows[wi]
                                if w.hi <= pos || w.lo >= cEnd { continue }
                                let s = max(w.lo, pos) - pos
                                let e = min(w.hi, cEnd) - pos
                                var acc = 0.0
                                for idx in s..<e { let v = Double(ch[idx]); acc += v * v }
                                sums[wi] += acc
                                counts[wi] += (e - s)
                            }
                        }
                        pos += n
                    }
                    let rms = zip(sums, counts).map { sum, cnt -> Double in cnt > 0 ? sqrt(sum / Double(cnt)) : 0.2 }
                    let loR = rms.min() ?? 0.0, span = max(0.0001, (rms.max() ?? 1.0) - loR)
                    energies = rms.map { ($0 - loR) / span }
                }
            }
            DispatchQueue.main.async {
                self.beatTimestamps = chosen; self.beatEnergies = energies
                if isFullMatch && totalSec > 1.0 {
                    self.slideDuration = max(1.5, min(12.0, totalSec / Double(count)))
                    self.applyMusicMatchedStyle(step: 0, energy: energies.first ?? 0.3)
                }
            }
        }
    }

    private func toggleSlideshowFullScreen() {
        isFullScreenStage.toggle()
        if let win = NSApp.keyWindow ?? NSApp.mainWindow {
            if win.styleMask.contains(.fullScreen) != isFullScreenStage {
                win.toggleFullScreen(nil)
            }
        }
    }

    private func togglePlayPause() {
        isPlaying.toggle()
        audio.setPaused(!isPlaying)
        if isPlaying { triggerKenBurnsAnimation(for: currentIndex) }
    }

    private func advanceSlide(by delta: Int) {
        guard !slides.isEmpty else { return }
        let next = currentIndex + delta
        if next >= slides.count {
            if loopSlideshow { loadSlide(at: 0, animateKB: true) }
            else if matchMusicEnabled && audio.selectedTrack != .none {
                loadSlide(at: slides.count - 1, animateKB: false)
            }
            else { isPlaying = false; audio.setPaused(true) }
        } else if next < 0 {
            loadSlide(at: slides.count - 1, animateKB: true)
        } else {
            loadSlide(at: next, animateKB: true)
        }
    }

    private func loadSlide(at idx: Int, animateKB: Bool) {
        guard idx >= 0, idx < slides.count else { return }
        currentIndex = idx
        let asset = slides[idx]
        if let cached = cachedSlide(asset.localIdentifier) {
            currentImage = cached
            if animateKB { triggerKenBurnsAnimation(for: idx) }
        } else {
            fetchRenderedSlideImage(for: asset) { img in
                guard let img = img else { return }
                cacheSlide(img, asset.localIdentifier)
                if currentIndex == idx {
                    currentImage = img
                    if animateKB { triggerKenBurnsAnimation(for: idx) }
                }
            }
        }
        for offset in 1...2 {
            let preIdx = (idx + offset) % slides.count
            let preAsset = slides[preIdx]
            if cachedSlide(preAsset.localIdentifier) == nil {
                fetchRenderedSlideImage(for: preAsset) { img in
                    if let img { cacheSlide(img, preAsset.localIdentifier) }
                }
            }
        }
    }

    private func triggerKenBurnsAnimation(for idx: Int) {
        let dir = idx % 4
        let startScale: CGFloat = (dir % 2 == 0) ? 1.0 : 1.12
        let endScale: CGFloat = (dir % 2 == 0) ? 1.12 : 1.0
        let startX: CGFloat = (dir == 0) ? -18 : (dir == 1 ? 18 : 0)
        let endX: CGFloat = (dir == 0) ? 18 : (dir == 1 ? -18 : 0)
        let startY: CGFloat = (dir == 2) ? -12 : (dir == 3 ? 12 : 0)
        let endY: CGFloat = (dir == 2) ? 12 : (dir == 3 ? -12 : 0)
        kbScale = startScale
        kbOffset = CGSize(width: startX, height: startY)
        withAnimation(.easeInOut(duration: slideDuration)) {
            kbScale = endScale
            kbOffset = CGSize(width: endX, height: endY)
        }
    }

    private func fetchRenderedSlideImage(for asset: PHAsset, completion: @escaping (NSImage?) -> Void) {
        let aid = asset.localIdentifier
        if let diskCached = EditPreviewCache.loadImage(for: aid) {
            DispatchQueue.main.async { completion(diskCached) }
            return
        }
        let recipe = (aid == store.selectedAsset?.localIdentifier) ? store.recipe : (store.loadSidecar(for: aid) ?? EditRecipe())
        let hasRecipe = (recipe != EditRecipe())
        let opts = PHImageRequestOptions()
        opts.version = .current
        opts.deliveryMode = .highQualityFormat
        opts.isNetworkAccessAllowed = true
        opts.resizeMode = .fast
        PHImageManager.default().requestImage(for: asset, targetSize: CGSize(width: 1920, height: 1080), contentMode: .aspectFit, options: opts) { img, info in
            if (info?[PHImageResultIsDegradedKey] as? Bool) ?? false { return }
            guard let img = img else { DispatchQueue.main.async { completion(nil) }; return }
            if !hasRecipe { DispatchQueue.main.async { completion(img) }; return }
            DispatchQueue.global(qos: .userInitiated).async {
                guard let cgIn = img.cgImage(forProposedRect: nil, context: nil, hints: nil) else {
                    DispatchQueue.main.async { completion(img) }; return
                }
                let ci = CIImage(cgImage: cgIn)
                let (mergedRec, _) = store.mergedRecipeWithGcLight(recipe)
                var filtered = store.applyGcLensCorrection(to: store.applyFilters(to: ci, recipe: mergedRec, masterURL: nil), recipe: recipe, exifLens: "", settingsText: "")
                if filtered.extent.origin != .zero && !filtered.extent.isInfinite {
                    filtered = filtered.transformed(by: CGAffineTransform(translationX: -filtered.extent.origin.x, y: -filtered.extent.origin.y))
                }
                if let cgOut = store.ciContext.createCGImage(filtered, from: filtered.extent) {
                    let out = NSImage(cgImage: cgOut, size: NSSize(width: cgOut.width, height: cgOut.height))
                    DispatchQueue.main.async { completion(out) }
                } else {
                    DispatchQueue.main.async { completion(img) }
                }
            }
        }
    }

    private func saveSlideshowVideoToActiveAlbum() {
        let wasPlaying = isPlaying
        isPlaying = false
        audio.setPaused(true)
        let targetAlbumID = store.selectedAlbumID
        let cleanTitle = showTitle.replacingOccurrences(of: "/", with: "-")
        let fileName = "\(cleanTitle.isEmpty ? "PhotoCommander_Slideshow" : cleanTitle)_\(Int(Date().timeIntervalSince1970)).mp4"
        let outURL = FileManager.default.temporaryDirectory.appendingPathComponent(fileName)

        isExportingVideo = true
        exportProgress = 0.02
        exportStatus = "Preparing Slides for Apple Photos…"
        let assetsToRender = slides
        let durationPerSlide = (beatSyncEnabled && beatTimestamps.count >= 2) ? { guard let lo = beatTimestamps.first, let hi = beatTimestamps.last else { return slideDuration }; return max(1.5, min(8.0, (hi - lo) / Double(beatTimestamps.count - 1))) }() : slideDuration
        let useKB = kenBurnsEnabled
        let audioURL = audio.currentAudioURL()

        exportTask?.cancel()
        exportTask = Task.detached(priority: .userInitiated) {
            var orderedResults = [NSImage?](repeating: nil, count: assetsToRender.count)
            var loadedCount = 0
            await withTaskGroup(of: (Int, NSImage?).self) { group in
                var nextIdx = 0
                func enqueue() {
                    guard nextIdx < assetsToRender.count, !Task.isCancelled else { return }
                    let idx = nextIdx; nextIdx += 1
                    let asset = assetsToRender[idx]
                    group.addTask {
                        if let cached = await MainActor.run(body: { self.cachedSlide(asset.localIdentifier) }) {
                            return (idx, cached)
                        }
                        let loaded = await withCheckedContinuation { (cont: CheckedContinuation<NSImage?, Never>) in
                            self.fetchRenderedSlideImage(for: asset) { cont.resume(returning: $0) }
                        }
                        if let loaded {
                            await MainActor.run { self.cacheSlide(loaded, asset.localIdentifier) }
                        }
                        return (idx, loaded)
                    }
                }
                for _ in 0..<min(4, assetsToRender.count) { enqueue() }
                for await (idx, img) in group {
                    if Task.isCancelled { group.cancelAll(); break }
                    orderedResults[idx] = img
                    loadedCount += 1
                    let snapCount = loadedCount
                    await MainActor.run {
                        self.exportProgress = 0.05 + 0.25 * (Double(snapCount) / Double(max(1, assetsToRender.count)))
                        self.exportStatus = "Loading RAW Slides (\(snapCount)/\(assetsToRender.count))…"
                    }
                    enqueue()
                }
            }
            let images = orderedResults.compactMap { $0 }
            let ok = await SlideshowVideoExporter.exportMovie(images: images, slideDuration: durationPerSlide, kenBurns: useKB, audioURL: audioURL, outputURL: outURL, onWarning: { msg in
                Task { @MainActor in self.exportStatus = msg }
            }) { prog in
                Task { @MainActor in
                    self.exportProgress = 0.30 + 0.65 * prog
                    self.exportStatus = "Rendering 1080p MP4 (\(Int(prog * 100))%)…"
                }
            }
            guard ok else {
                await MainActor.run {
                    self.isExportingVideo = false
                    if wasPlaying { self.togglePlayPause() }
                }
                return
            }
            await MainActor.run {
                self.exportProgress = 0.98
                self.exportStatus = "Saving video into Apple Photos album…"
            }
            var createdID: String? = nil
            let savedToPhotos: Bool = await withCheckedContinuation { cont in
                PHPhotoLibrary.shared().performChanges({
                    let req = PHAssetCreationRequest.creationRequestForAssetFromVideo(atFileURL: outURL)
                    if let ph = req?.placeholderForCreatedAsset {
                        createdID = ph.localIdentifier
                        if !targetAlbumID.isEmpty,
                           !targetAlbumID.hasPrefix("SMART_"),
                           !targetAlbumID.hasPrefix("MEDIA_"),
                           !targetAlbumID.hasPrefix("OTHER_"),
                           !["ALL_PHOTOS", "RECENTLY_DELETED", "COLLECTIONS_HOME", "PEOPLE_ALL", "MEMORIES_ALL", "ALL_ALBUMS"].contains(targetAlbumID),
                           let album = PHAssetCollection.fetchAssetCollections(withLocalIdentifiers: [targetAlbumID], options: nil).firstObject,
                           let albumReq = PHAssetCollectionChangeRequest(for: album) {
                            albumReq.addAssets([ph] as NSFastEnumeration)
                        }
                    }
                }) { success, _ in
                    cont.resume(returning: success)
                }
            }
            try? FileManager.default.removeItem(at: outURL)
            await MainActor.run {
                self.isExportingVideo = false
                if savedToPhotos {
                    self.store.invalidateAlbumCache(for: targetAlbumID)
                    self.store.loadAssets()
                    self.store.statusText = "Saved slideshow video to Apple Photos album ✓"
                    self.savedBannerText = "Saved to Album ✓"
                    DispatchQueue.main.asyncAfter(deadline: .now() + 2.2) { self.savedBannerText = nil }
                } else {
                    self.store.statusText = "Could not save slideshow video to Apple Photos"
                }
                if wasPlaying { self.togglePlayPause() }
            }
        }
    }

    private func exportSlideshowMovie() {
        let wasPlaying = isPlaying
        isPlaying = false
        audio.setPaused(true)
        let panel = NSSavePanel()
        panel.allowedContentTypes = [.mpeg4Movie]
        let cleanTitle = showTitle.replacingOccurrences(of: "/", with: "-")
        panel.nameFieldStringValue = "\(cleanTitle.isEmpty ? "PhotoComandor_Slideshow" : cleanTitle).mp4"
        guard panel.runModal() == .OK, let outURL = panel.url else {
            if wasPlaying { togglePlayPause() }
            return
        }
        isExportingVideo = true
        exportProgress = 0.02
        exportStatus = "Preparing Slides…"
        let assetsToRender = slides
        let durationPerSlide = (beatSyncEnabled && beatTimestamps.count >= 2) ? { guard let lo = beatTimestamps.first, let hi = beatTimestamps.last else { return slideDuration }; return max(1.5, min(8.0, (hi - lo) / Double(beatTimestamps.count - 1))) }() : slideDuration
        let useKB = kenBurnsEnabled
        let audioURL = audio.currentAudioURL()
        exportTask?.cancel()
        exportTask = Task.detached(priority: .userInitiated) {
            var orderedResults = [NSImage?](repeating: nil, count: assetsToRender.count)
            var loadedCount = 0
            await withTaskGroup(of: (Int, NSImage?).self) { group in
                var nextIdx = 0
                func enqueue() {
                    guard nextIdx < assetsToRender.count, !Task.isCancelled else { return }
                    let idx = nextIdx; nextIdx += 1
                    let asset = assetsToRender[idx]
                    group.addTask {
                        if let cached = await MainActor.run(body: { self.cachedSlide(asset.localIdentifier) }) {
                            return (idx, cached)
                        }
                        let loaded = await withCheckedContinuation { (cont: CheckedContinuation<NSImage?, Never>) in
                            self.fetchRenderedSlideImage(for: asset) { cont.resume(returning: $0) }
                        }
                        if let loaded {
                            await MainActor.run { self.cacheSlide(loaded, asset.localIdentifier) }
                        }
                        return (idx, loaded)
                    }
                }
                for _ in 0..<min(4, assetsToRender.count) { enqueue() }
                for await (idx, img) in group {
                    if Task.isCancelled { group.cancelAll(); break }
                    orderedResults[idx] = img
                    loadedCount += 1
                    let snapCount = loadedCount
                    await MainActor.run {
                        self.exportProgress = 0.05 + 0.25 * (Double(snapCount) / Double(max(1, assetsToRender.count)))
                        self.exportStatus = "Loading RAW Slides (\(snapCount)/\(assetsToRender.count))…"
                    }
                    enqueue()
                }
            }
            let images = orderedResults.compactMap { $0 }
            let ok = await SlideshowVideoExporter.exportMovie(images: images, slideDuration: durationPerSlide, kenBurns: useKB, audioURL: audioURL, outputURL: outURL, onWarning: { msg in
                Task { @MainActor in self.exportStatus = msg }
            }) { prog in
                Task { @MainActor in
                    self.exportProgress = 0.30 + 0.70 * prog
                    self.exportStatus = "Encoding 1080p MP4 (\(Int(prog * 100))%)…"
                }
            }
            await MainActor.run {
                self.isExportingVideo = false
                if ok { NSWorkspace.shared.activateFileViewerSelecting([outURL]) }
            }
        }
    }
}

private struct SlideshowKeyCatcher: NSViewRepresentable {
    var onSpace: () -> Void; var onLeft: () -> Void; var onRight: () -> Void; var onEscape: () -> Void; var onMute: () -> Void; var onFullScreen: () -> Void
    func makeNSView(context: Context) -> KeyView {
        let v = KeyView()
        v.onSpace = onSpace; v.onLeft = onLeft; v.onRight = onRight; v.onEscape = onEscape; v.onMute = onMute; v.onFullScreen = onFullScreen
        DispatchQueue.main.async { v.window?.makeFirstResponder(v) }
        return v
    }
    func updateNSView(_ nsView: KeyView, context: Context) {
        nsView.onSpace = onSpace; nsView.onLeft = onLeft; nsView.onRight = onRight; nsView.onEscape = onEscape; nsView.onMute = onMute; nsView.onFullScreen = onFullScreen
    }
    final class KeyView: NSView {
        var onSpace: (() -> Void)?; var onLeft: (() -> Void)?; var onRight: (() -> Void)?; var onEscape: (() -> Void)?; var onMute: (() -> Void)?; var onFullScreen: (() -> Void)?
        override var acceptsFirstResponder: Bool { true }
        override func keyDown(with event: NSEvent) {
            switch event.keyCode {
            case 49: onSpace?(); case 123: onLeft?(); case 124: onRight?(); case 53: onEscape?(); case 46: onMute?(); case 3: onFullScreen?()
            default: super.keyDown(with: event)
            }
        }
    }
}

enum SlideshowVideoExporter {
    /// Pre-scales a slide once to fit 1920x1080 with 1.12x Ken Burns headroom so per-frame drawing is 8x faster.
    private static func prepareSlideCG(_ img: NSImage, width: Int, height: Int, kenBurns: Bool) -> CGImage? {
        var rect = CGRect(origin: .zero, size: img.size)
        guard let cg = img.cgImage(forProposedRect: &rect, context: nil, hints: nil), cg.width > 0, cg.height > 0 else { return nil }
        let aspect = Double(cg.width) / Double(cg.height)
        let canvasAspect = Double(width) / Double(height)
        var drawW = Double(width), drawH = Double(height)
        if aspect > canvasAspect { drawH = drawW / aspect } else { drawW = drawH * aspect }
        let headroom = kenBurns ? 1.12 : 1.0
        let targetW = max(2, Int((drawW * headroom).rounded()))
        let targetH = max(2, Int((drawH * headroom).rounded()))
        if cg.width <= targetW + 64 && cg.height <= targetH + 64 { return cg }
        let cs = CGColorSpaceCreateDeviceRGB()
        guard let ctx = CGContext(data: nil, width: targetW, height: targetH, bitsPerComponent: 8, bytesPerRow: targetW * 4, space: cs, bitmapInfo: CGImageAlphaInfo.premultipliedFirst.rawValue | CGBitmapInfo.byteOrder32Little.rawValue) else { return cg }
        ctx.interpolationQuality = .high
        ctx.draw(cg, in: CGRect(x: 0, y: 0, width: targetW, height: targetH))
        return ctx.makeImage() ?? cg
    }

    static func exportMovie(images: [NSImage], slideDuration: Double, kenBurns: Bool, audioURL: URL?, outputURL: URL, onWarning: (@Sendable (String) -> Void)? = nil, progress: @escaping (Double) -> Void) async -> Bool {
        guard !images.isEmpty else { return false }
        let width = 1920, height = 1080, fps: Int32 = 30
        let preparedSlides = images.compactMap { prepareSlideCG($0, width: width, height: height, kenBurns: kenBurns) }
        guard !preparedSlides.isEmpty else { return false }

        let tempVideoURL = FileManager.default.temporaryDirectory.appendingPathComponent("slide_video_\(UUID().uuidString).mp4")
        try? FileManager.default.removeItem(at: tempVideoURL); try? FileManager.default.removeItem(at: outputURL)
        let framesPerSlide = max(15, Int(slideDuration * Double(fps)))
        let fadeFrames = min(15, framesPerSlide / 4)
        guard let writer = try? AVAssetWriter(outputURL: tempVideoURL, fileType: .mp4) else { return false }
        let videoSettings: [String: Any] = [
            AVVideoCodecKey: AVVideoCodecType.h264,
            AVVideoWidthKey: width,
            AVVideoHeightKey: height,
            AVVideoCompressionPropertiesKey: [
                AVVideoAverageBitRateKey: 14_000_000,
                AVVideoProfileLevelKey: AVVideoProfileLevelH264HighAutoLevel
            ]
        ]
        let input = AVAssetWriterInput(mediaType: .video, outputSettings: videoSettings)
        input.expectsMediaDataInRealTime = false
        let adaptor = AVAssetWriterInputPixelBufferAdaptor(assetWriterInput: input, sourcePixelBufferAttributes: [
            kCVPixelBufferPixelFormatTypeKey as String: Int(kCVPixelFormatType_32BGRA),
            kCVPixelBufferWidthKey as String: width,
            kCVPixelBufferHeightKey as String: height
        ])
        guard writer.canAdd(input) else { return false }
        writer.add(input); writer.startWriting(); writer.startSession(atSourceTime: .zero)

        let totalFrames = preparedSlides.count * framesPerSlide
        let colorSpace = CGColorSpaceCreateDeviceRGB()
        let bmpInfo = CGImageAlphaInfo.premultipliedFirst.rawValue | CGBitmapInfo.byteOrder32Little.rawValue

        for frameIdx in 0..<totalFrames {
            if Task.isCancelled {
                writer.cancelWriting()
                try? FileManager.default.removeItem(at: tempVideoURL)
                return false
            }
            while !input.isReadyForMoreMediaData {
                try? await Task.sleep(nanoseconds: 1_500_000)
            }
            autoreleasepool {
                let slideIdx = min(preparedSlides.count - 1, frameIdx / framesPerSlide)
                let localFrame = frameIdx % framesPerSlide
                let tNorm = Double(localFrame) / Double(max(1, framesPerSlide - 1))
                var pbOut: CVPixelBuffer?
                if let pool = adaptor.pixelBufferPool {
                    CVPixelBufferPoolCreatePixelBuffer(nil, pool, &pbOut)
                }
                if let pb = pbOut {
                    CVPixelBufferLockBaseAddress(pb, [])
                    if let ctx = CGContext(data: CVPixelBufferGetBaseAddress(pb), width: width, height: height, bitsPerComponent: 8, bytesPerRow: CVPixelBufferGetBytesPerRow(pb), space: colorSpace, bitmapInfo: bmpInfo) {
                        ctx.interpolationQuality = .medium
                        ctx.setFillColor(CGColor(red: 0, green: 0, blue: 0, alpha: 1))
                        ctx.fill(CGRect(x: 0, y: 0, width: width, height: height))
                        if localFrame < fadeFrames && slideIdx > 0 {
                            drawPreparedCG(preparedSlides[slideIdx - 1], in: ctx, width: width, height: height, slideIdx: slideIdx - 1, t: 1.0, kenBurns: kenBurns, alpha: 1.0 - (Double(localFrame) / Double(fadeFrames)))
                        }
                        let curAlpha = (localFrame < fadeFrames && slideIdx > 0) ? (Double(localFrame) / Double(fadeFrames)) : 1.0
                        drawPreparedCG(preparedSlides[slideIdx], in: ctx, width: width, height: height, slideIdx: slideIdx, t: tNorm, kenBurns: kenBurns, alpha: curAlpha)
                    }
                    CVPixelBufferUnlockBaseAddress(pb, [])
                    adaptor.append(pb, withPresentationTime: CMTime(value: CMTimeValue(frameIdx), timescale: fps))
                }
            }
            if frameIdx % 30 == 0 { progress(Double(frameIdx) / Double(totalFrames)) }
        }
        input.markAsFinished(); await writer.finishWriting()

        guard let audioURL = audioURL else {
            try? FileManager.default.moveItem(at: tempVideoURL, to: outputURL)
            return true
        }
        let comp = AVMutableComposition(), videoAsset = AVURLAsset(url: tempVideoURL), audioAsset = AVURLAsset(url: audioURL)
        do {
            let vTracks = try await videoAsset.loadTracks(withMediaType: .video), vDur = try await videoAsset.load(.duration)
            if let vTrack = vTracks.first, let compV = comp.addMutableTrack(withMediaType: .video, preferredTrackID: kCMPersistentTrackID_Invalid) {
                try compV.insertTimeRange(CMTimeRange(start: .zero, duration: vDur), of: vTrack, at: .zero)
            }
            let aTracks = try await audioAsset.loadTracks(withMediaType: .audio), aDur = try await audioAsset.load(.duration)
            if let aTrack = aTracks.first, aDur.seconds > 0.1, let compA = comp.addMutableTrack(withMediaType: .audio, preferredTrackID: kCMPersistentTrackID_Invalid) {
                var cursor = CMTime.zero
                while cursor < vDur {
                    let chunk = CMTimeMinimum(aDur, CMTimeSubtract(vDur, cursor))
                    try compA.insertTimeRange(CMTimeRange(start: .zero, duration: chunk), of: aTrack, at: cursor)
                    cursor = CMTimeAdd(cursor, chunk)
                }
            }
            // Encode audio to AAC (.m4a) first so Passthrough can mux H.264 + AAC cleanly into .mp4 with full sound
            let tempAAC = FileManager.default.temporaryDirectory.appendingPathComponent("slide_audio_\(UUID().uuidString).m4a")
            defer { try? FileManager.default.removeItem(at: tempAAC) }
            let audioOnlyComp = AVMutableComposition()
            if let srcATrack = aTracks.first, aDur.seconds > 0.1,
               let dstATrack = audioOnlyComp.addMutableTrack(withMediaType: .audio, preferredTrackID: kCMPersistentTrackID_Invalid) {
                var cursor = CMTime.zero
                while cursor < vDur {
                    let chunk = CMTimeMinimum(aDur, CMTimeSubtract(vDur, cursor))
                    try dstATrack.insertTimeRange(CMTimeRange(start: .zero, duration: chunk), of: srcATrack, at: cursor)
                    cursor = CMTimeAdd(cursor, chunk)
                }
            }
            if let aacExp = AVAssetExportSession(asset: audioOnlyComp, presetName: AVAssetExportPresetAppleM4A) {
                try? await aacExp.export(to: tempAAC, as: .m4a)
            }
            if FileManager.default.fileExists(atPath: tempAAC.path) {
                let finalComp = AVMutableComposition()
                if let vTrack = vTracks.first, let cv = finalComp.addMutableTrack(withMediaType: .video, preferredTrackID: kCMPersistentTrackID_Invalid) {
                    try cv.insertTimeRange(CMTimeRange(start: .zero, duration: vDur), of: vTrack, at: .zero)
                }
                let aacAsset = AVURLAsset(url: tempAAC)
                if let aacTrack = try? await aacAsset.loadTracks(withMediaType: .audio).first,
                   let ca = finalComp.addMutableTrack(withMediaType: .audio, preferredTrackID: kCMPersistentTrackID_Invalid) {
                    let aacDur = (try? await aacAsset.load(.duration)) ?? vDur
                    try? ca.insertTimeRange(CMTimeRange(start: .zero, duration: CMTimeMinimum(vDur, aacDur)), of: aacTrack, at: .zero)
                }
                if let passExp = AVAssetExportSession(asset: finalComp, presetName: AVAssetExportPresetPassthrough) {
                    try await passExp.export(to: outputURL, as: .mp4)
                    try? FileManager.default.removeItem(at: tempVideoURL)
                    return true
                }
            }
            guard let exporter = AVAssetExportSession(asset: comp, presetName: AVAssetExportPresetHighestQuality) else {
                try? FileManager.default.moveItem(at: tempVideoURL, to: outputURL); return true
            }
            try await exporter.export(to: outputURL, as: .mp4)
            try? FileManager.default.removeItem(at: tempVideoURL)
            return true
        } catch {
            try? FileManager.default.moveItem(at: tempVideoURL, to: outputURL)
            onWarning?("Audio track could not be mixed — exported video without sound.")
            return true
        }
    }

    private static func drawPreparedCG(_ cg: CGImage, in ctx: CGContext, width: Int, height: Int, slideIdx: Int, t: Double, kenBurns: Bool, alpha: Double) {
        ctx.saveGState(); ctx.setAlpha(alpha)
        let aspect = Double(cg.width) / Double(cg.height), canvasAspect = Double(width) / Double(height)
        var drawW = Double(width), drawH = Double(height)
        if aspect > canvasAspect { drawH = drawW / aspect } else { drawW = drawH * aspect }
        let dir = slideIdx % 2
        let scale = kenBurns ? (dir == 0 ? (1.0 + 0.10 * t) : (1.10 - 0.10 * t)) : 1.0
        let panX = kenBurns ? (dir == 0 ? (-20.0 + 40.0 * t) : (20.0 - 40.0 * t)) : 0.0
        let finalW = drawW * scale, finalH = drawH * scale
        ctx.draw(cg, in: CGRect(x: (Double(width) - finalW) * 0.5 + panX, y: (Double(height) - finalH) * 0.5, width: finalW, height: finalH))
        ctx.restoreGState()
    }
}
