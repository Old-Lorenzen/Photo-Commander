import SwiftUI
import ImageCaptureCore
import Combine
import Photos
import ImageIO

enum TetherCopyMode: String, CaseIterable, Identifiable {
    case none = "None"
    case lastCapture = "Copy from Last"
    case clipboard = "Copy from Clipboard"
    var id: String { rawValue }
}

final class TetherCaptureManager: NSObject, ObservableObject, ICDeviceBrowserDelegate, ICCameraDeviceDelegate, ICCameraDeviceDownloadDelegate {
    static let shared = TetherCaptureManager()

    @Published var cameras: [ICCameraDevice] = []
    @Published var activeCamera: ICCameraDevice?
    @Published var isSessionOpen: Bool = false
    @Published var isTetheringActive: Bool = false
    @Published var statusMessage: String = "No Camera Connected"

    // Capture One–style Next Capture Naming & Destination
    @Published var baseName: String = "Studio_Shot"
    @Published var sequenceCounter: Int = 1
    @Published var destinationPath: String = (NSHomeDirectory() + "/Pictures/Photo Commander Tether")
    @Published var autoImportToLibrary: Bool = true
    @Published var copyAdjustmentsMode: TetherCopyMode = .lastCapture
    @Published var autoSelectNewCapture: Bool = true

    // Live Camera HUD Telemetry & Last Capture
    @Published var shutterSpeedLabel: String = "1/160"
    @Published var apertureLabel: String = "f/2.8"
    @Published var isoLabel: String = "ISO 100"
    @Published var whiteBalanceLabel: String = "5500K"
    @Published var batteryLevel: Int = 100
    @Published var capturedFiles: [URL] = []
    @Published var lastCapturedImage: NSImage?
    @Published var lastCapturedFilename: String = "—"

    private let browser = ICDeviceBrowser()
    private var lastRecipeSnapshot: EditRecipe?
    weak var attachedStore: LibraryStore?

    override init() {
        super.init()
        browser.delegate = self
        let combinedRaw = ICDeviceTypeMask.camera.rawValue | ICDeviceLocationTypeMask.local.rawValue | ICDeviceLocationTypeMask.shared.rawValue
        if let mask = ICDeviceTypeMask(rawValue: combinedRaw) {
            browser.browsedDeviceTypeMask = mask
        }
        browser.start()
    }

    var formattedNextFilename: String {
        String(format: "%@_%04d.JPG", baseName.isEmpty ? "Capture" : baseName, sequenceCounter)
    }

    func selectDestinationFolder() {
        let panel = NSOpenPanel()
        panel.canChooseFiles = false
        panel.canChooseDirectories = true
        panel.canCreateDirectories = true
        if panel.runModal() == .OK, let url = panel.url {
            destinationPath = url.path
        }
    }

    func toggleSession() {
        guard let cam = activeCamera ?? cameras.first else {
            statusMessage = "Connect a USB / PTP camera"
            return
        }
        activeCamera = cam
        if isSessionOpen {
            cam.requestCloseSession()
        } else {
            cam.delegate = self
            statusMessage = "Opening session on \(cam.name ?? "Camera")..."
            cam.requestOpenSession()
        }
    }

    func triggerShutter(store: LibraryStore) {
        attachedStore = store
        guard let cam = activeCamera, isSessionOpen else {
            statusMessage = "Open camera session first"
            return
        }
        if copyAdjustmentsMode == .lastCapture {
            lastRecipeSnapshot = store.recipe
        }
        statusMessage = "Releasing shutter..."
        cam.requestTakePicture()
    }

    // MARK: - ICDeviceBrowserDelegate
    func deviceBrowser(_ browser: ICDeviceBrowser, didAdd device: ICDevice, moreComing: Bool) {
        guard let cam = device as? ICCameraDevice else { return }
        DispatchQueue.main.async {
            if !self.cameras.contains(where: { $0.uuidString == cam.uuidString }) {
                self.cameras.append(cam)
            }
            if self.activeCamera == nil {
                self.activeCamera = cam
                self.statusMessage = "\(cam.name ?? "Camera") Ready"
            }
        }
    }

    func deviceBrowser(_ browser: ICDeviceBrowser, didRemove device: ICDevice, moreGoing: Bool) {
        DispatchQueue.main.async {
            self.cameras.removeAll { $0.uuidString == device.uuidString }
            if self.activeCamera?.uuidString == device.uuidString {
                self.activeCamera = self.cameras.first
                self.isSessionOpen = false
                self.isTetheringActive = false
                self.statusMessage = self.activeCamera?.name ?? "No Camera Connected"
            }
        }
    }

    // MARK: - ICCameraDeviceDelegate
    func device(_ device: ICDevice, didOpenSessionWithError error: Error?) {
        DispatchQueue.main.async {
            if let error {
                self.statusMessage = "Session error: \(error.localizedDescription)"
                return
            }
            self.isSessionOpen = true
            self.isTetheringActive = true
            self.statusMessage = "Connected • \(device.name ?? "Camera")"
            if let cam = device as? ICCameraDevice {
                self.batteryLevel = cam.batteryLevel
            }
        }
    }

    func device(_ device: ICDevice, didCloseSessionWithError error: Error?) {
        DispatchQueue.main.async {
            self.isSessionOpen = false
            self.isTetheringActive = false
            self.statusMessage = "\(device.name ?? "Camera") Disconnected"
        }
    }

    func didRemove(_ device: ICDevice) {}
    func cameraDevice(_ camera: ICCameraDevice, didAdd items: [ICCameraItem]) {
        guard isTetheringActive else { return }
        for item in items {
            if let file = item as? ICCameraFile {
                downloadTetheredFile(file, from: camera)
            }
        }
    }
    func cameraDevice(_ camera: ICCameraDevice, didRemove items: [ICCameraItem]) {}
    func cameraDevice(_ camera: ICCameraDevice, didReceiveThumbnail thumbnail: CGImage?, for item: ICCameraItem, error: Error?) {}
    func cameraDevice(_ camera: ICCameraDevice, didReceiveMetadata metadata: [AnyHashable : Any]?, for item: ICCameraItem, error: Error?) {
        if let meta = metadata as? [String: Any] {
            DispatchQueue.main.async { self.parseExifDict(meta); self.batteryLevel = camera.batteryLevel }
        }
    }
    func cameraDevice(_ camera: ICCameraDevice, didRenameItems items: [ICCameraItem]) {}
    func cameraDeviceDidChangeCapability(_ camera: ICCameraDevice) {
        DispatchQueue.main.async { self.isTetheringActive = camera.tetheredCaptureEnabled }
    }
    func cameraDevice(_ camera: ICCameraDevice, didReceivePTPEvent eventData: Data) {}
    func deviceDidBecomeReady(withCompleteContentCatalog device: ICCameraDevice) {
        DispatchQueue.main.async {
            self.isTetheringActive = true
            self.statusMessage = "Tether Ready • \(device.name ?? "Camera")"
        }
    }
    func cameraDeviceDidRemoveAccessRestriction(_ device: ICDevice) {}
    func cameraDeviceDidEnableAccessRestriction(_ device: ICDevice) {}

    private func downloadTetheredFile(_ file: ICCameraFile, from camera: ICCameraDevice) {
        let dirURL = URL(fileURLWithPath: destinationPath, isDirectory: true)
        try? FileManager.default.createDirectory(at: dirURL, withIntermediateDirectories: true)
        let ext = (file.name as NSString?)?.pathExtension.isEmpty == false ? (file.name! as NSString).pathExtension : "JPG"
        let cleanBase = baseName.isEmpty ? "Capture" : baseName
        let seq = sequenceCounter
        sequenceCounter += 1
        let saveName = String(format: "%@_%04d.%@", cleanBase, seq, ext)
        let opts: [ICDownloadOption: Any] = [
            .downloadsDirectoryURL: dirURL,
            .saveAsFilename: saveName,
            .overwrite: true
        ]
        camera.requestDownloadFile(file, options: opts, downloadDelegate: self, didDownloadSelector: #selector(didDownloadFile(_:error:options:contextInfo:)), contextInfo: nil)
    }

    @objc func didDownloadFile(_ file: ICCameraFile, error: Error?, options: [String: Any], contextInfo: UnsafeMutableRawPointer?) {
        DispatchQueue.main.async {
            if let error {
                self.statusMessage = "Download failed: \(error.localizedDescription)"
                return
            }
            let savedName = (options[ICDownloadOption.saveAsFilename.rawValue] as? String) ?? (file.name ?? "Capture.JPG")
            let fullURL = URL(fileURLWithPath: self.destinationPath).appendingPathComponent(savedName)
            self.lastCapturedFilename = savedName
            self.capturedFiles.insert(fullURL, at: 0)
            self.lastCapturedImage = NSImage(contentsOf: fullURL)
            self.updateHUDFromImageURL(fullURL)
            if self.autoImportToLibrary { self.importTetheredShotToLibrary(url: fullURL) }
            self.statusMessage = "Captured \(savedName)"
        }
    }

    private func updateHUDFromImageURL(_ url: URL) {
        guard let src = CGImageSourceCreateWithURL(url as CFURL, nil),
              let props = CGImageSourceCopyPropertiesAtIndex(src, 0, nil) as? [String: Any] else { return }
        parseExifDict(props)
        if let cam = activeCamera { batteryLevel = cam.batteryLevel }
    }

    private func parseExifDict(_ props: [String: Any]) {
        let exif = (props[kCGImagePropertyExifDictionary as String] as? [String: Any]) ?? props
        if let exp = exif[kCGImagePropertyExifExposureTime as String] as? Double, exp > 0 {
            shutterSpeedLabel = exp < 1.0 ? "1/\(Int(round(1.0 / exp)))" : String(format: "%.1fs", exp)
        }
        if let f = exif[kCGImagePropertyExifFNumber as String] as? Double, f > 0 {
            apertureLabel = String(format: "f/%.1f", f)
        }
        if let isos = exif[kCGImagePropertyExifISOSpeedRatings as String] as? [Int], let iso = isos.first {
            isoLabel = "ISO \(iso)"
        } else if let iso = exif[kCGImagePropertyExifISOSpeedRatings as String] as? Int {
            isoLabel = "ISO \(iso)"
        }
        if let wb = exif[kCGImagePropertyExifWhiteBalance as String] as? Int {
            whiteBalanceLabel = (wb == 0) ? "Auto WB" : "Manual WB"
        }
    }
}


struct TetheredCaptureInspectorView: View {
    @ObservedObject var store: LibraryStore
    @StateObject private var tether = TetherCaptureManager.shared
    @AppStorage("pcAdjustmentFontSize") private var adjFontSize: Double = 10
    @State private var expandCamera: Bool = true
    @State private var expandNaming: Bool = true
    @State private var expandSession: Bool = true

    var body: some View {
        ScrollView {
            Color.clear.frame(height: 0).onAppear { tether.attachedStore = store }
            VStack(spacing: 8) {
                StudioEVHistogramView(store: store)

                ApplePhotosSection(title: "Camera & Shutter", systemImage: "camera.shutter.button", isActive: tether.isSessionOpen, isExpanded: $expandCamera) {
                    VStack(spacing: 8) {
                        HStack(spacing: 6) {
                            Circle()
                                .fill(tether.isSessionOpen ? Color.green : (tether.cameras.isEmpty ? Color.gray : Color.orange))
                                .frame(width: 7, height: 7)
                            Text(tether.statusMessage)
                                .font(.system(size: CGFloat(adjFontSize), weight: .semibold))
                                .foregroundColor(.white.opacity(0.85))
                                .lineLimit(1)
                            Spacer()
                            if tether.isSessionOpen {
                                Label("\(tether.batteryLevel)%", systemImage: "battery.100")
                                    .font(.system(size: CGFloat(adjFontSize - 1), design: .monospaced))
                                    .foregroundColor(.white.opacity(0.6))
                            }
                        }

                        // Capture One–style Dark Camera Telemetry HUD
                        HStack(spacing: 0) {
                            hudReadout(label: "SHUTTER", value: tether.shutterSpeedLabel)
                            Divider().frame(height: 22).opacity(0.2)
                            hudReadout(label: "APERTURE", value: tether.apertureLabel)
                            Divider().frame(height: 22).opacity(0.2)
                            hudReadout(label: "ISO", value: tether.isoLabel)
                            Divider().frame(height: 22).opacity(0.2)
                            hudReadout(label: "WB", value: tether.whiteBalanceLabel)
                        }
                        .padding(.vertical, 6)
                        .background(RoundedRectangle(cornerRadius: 6).fill(Color(white: 0.09)))
                        .overlay(RoundedRectangle(cornerRadius: 6).stroke(Color.white.opacity(0.12), lineWidth: 1))

                        HStack(spacing: 8) {
                            Button(action: { tether.toggleSession() }) {
                                Text(tether.isSessionOpen ? "Disconnect" : "Connect Camera")
                                    .font(.system(size: CGFloat(adjFontSize), weight: .semibold))
                                    .frame(maxWidth: .infinity)
                                    .padding(.vertical, 5)
                            }
                            .buttonStyle(.bordered)
                            .tint(tether.isSessionOpen ? .red : .orange)

                            Button(action: { tether.triggerShutter(store: store) }) {
                                HStack(spacing: 5) {
                                    Image(systemName: "camera.circle.fill").font(.system(size: 13))
                                    Text("Capture")
                                }
                                .font(.system(size: CGFloat(adjFontSize), weight: .bold))
                                .frame(maxWidth: .infinity)
                                .padding(.vertical, 5)
                            }
                            .buttonStyle(.borderedProminent)
                            .tint(.orange)
                            .disabled(!tether.isSessionOpen)
                        }
                    }
                }

                ApplePhotosSection(title: "Next Capture Naming", systemImage: "textformat.123", isActive: true, isExpanded: $expandNaming) {
                    VStack(alignment: .leading, spacing: 7) {
                        HStack(spacing: 6) {
                            Text("Name").font(.system(size: CGFloat(adjFontSize))).foregroundColor(.white.opacity(0.6)).frame(width: 52, alignment: .leading)
                            TextField("Base Name", text: $tether.baseName)
                                .textFieldStyle(.roundedBorder)
                                .font(.system(size: CGFloat(adjFontSize)))
                        }
                        HStack(spacing: 6) {
                            Text("Counter").font(.system(size: CGFloat(adjFontSize))).foregroundColor(.white.opacity(0.6)).frame(width: 52, alignment: .leading)
                            Stepper(value: $tether.sequenceCounter, in: 1...99999) {
                                Text(String(format: "%04d", tether.sequenceCounter))
                                    .font(.system(size: CGFloat(adjFontSize), weight: .semibold, design: .monospaced))
                            }
                            Spacer()
                            Button("Reset") { tether.sequenceCounter = 1 }
                                .font(.system(size: CGFloat(adjFontSize - 1)))
                                .buttonStyle(.plain)
                                .foregroundColor(.orange)
                        }
                        HStack {
                            Text("Preview").font(.system(size: CGFloat(adjFontSize))).foregroundColor(.white.opacity(0.6)).frame(width: 52, alignment: .leading)
                            Text(tether.formattedNextFilename)
                                .font(.system(size: CGFloat(adjFontSize), weight: .medium, design: .monospaced))
                                .foregroundColor(.orange)
                        }
                        HStack(spacing: 6) {
                            Text("Folder").font(.system(size: CGFloat(adjFontSize))).foregroundColor(.white.opacity(0.6)).frame(width: 52, alignment: .leading)
                            Text((tether.destinationPath as NSString).lastPathComponent)
                                .font(.system(size: CGFloat(adjFontSize)))
                                .lineLimit(1)
                            Spacer()
                            Button("Choose...") { tether.selectDestinationFolder() }
                                .font(.system(size: CGFloat(adjFontSize - 1)))
                                .buttonStyle(.bordered)
                                .controlSize(.small)
                        }
                    }
                }

                ApplePhotosSection(title: "Next Capture Adjustments", systemImage: "wand.and.stars", isActive: tether.copyAdjustmentsMode != .none, isExpanded: $expandSession) {
                    VStack(alignment: .leading, spacing: 7) {
                        Picker("Style", selection: $tether.copyAdjustmentsMode) {
                            ForEach(TetherCopyMode.allCases) { mode in
                                Text(mode.rawValue).tag(mode)
                            }
                        }
                        .font(.system(size: CGFloat(adjFontSize)))
                        Toggle("Auto-Select Latest Shot", isOn: $tether.autoSelectNewCapture)
                            .font(.system(size: CGFloat(adjFontSize)))
                            .toggleStyle(.switch)
                            .controlSize(.small)

                        if let img = tether.lastCapturedImage {
                            VStack(alignment: .leading, spacing: 4) {
                                Image(nsImage: img)
                                    .resizable()
                                    .scaledToFit()
                                    .frame(maxHeight: 130)
                                    .cornerRadius(6)
                                    .overlay(RoundedRectangle(cornerRadius: 6).stroke(Color.white.opacity(0.15), lineWidth: 1))
                                Text("Last: \(tether.lastCapturedFilename) (\(tether.capturedFiles.count) in session)")
                                    .font(.system(size: CGFloat(adjFontSize - 1), design: .monospaced))
                                    .foregroundColor(.white.opacity(0.6))
                            }
                        }
                    }
                }
            }
            .padding(8)
        }
    }

    private func hudReadout(label: String, value: String) -> some View {
        VStack(spacing: 2) {
            Text(label).font(.system(size: 7.5, weight: .bold)).tracking(0.5).foregroundColor(.white.opacity(0.45))
            Text(value).font(.system(size: CGFloat(adjFontSize), weight: .bold, design: .monospaced)).foregroundColor(.white)
        }
        .frame(maxWidth: .infinity)
    }
}

extension TetherCaptureManager {
    func importTetheredShotToLibrary(url: URL) {
        nonisolated(unsafe) var createdID: String?
        let targetAlbumID = attachedStore?.selectedAlbumID
        let targetAlbum: PHAssetCollection? = (targetAlbumID != nil && targetAlbumID != "ALL_PHOTOS" && !(targetAlbumID!.hasPrefix("SMART_")))
            ? PHAssetCollection.fetchAssetCollections(withLocalIdentifiers: [targetAlbumID!], options: nil).firstObject : nil

        PHPhotoLibrary.shared().performChanges({
            let req = PHAssetChangeRequest.creationRequestForAssetFromImage(atFileURL: url)
            if let ph = req?.placeholderForCreatedAsset {
                createdID = ph.localIdentifier
                if let album = targetAlbum, let addReq = PHAssetCollectionChangeRequest(for: album) {
                    addReq.addAssets([ph] as NSArray)
                }
            }
        }) { success, _ in
            guard success, let id = createdID else { return }
            DispatchQueue.main.async {
                guard let store = self.attachedStore,
                      let asset = PHAsset.fetchAssets(withLocalIdentifiers: [id], options: nil).firstObject else { return }
                var copiedSnap: EditRecipe? = nil
                if self.copyAdjustmentsMode == .lastCapture, let snap = self.lastRecipeSnapshot {
                    copiedSnap = snap
                } else if self.copyAdjustmentsMode == .clipboard, let clip = store.liftedRecipe {
                    copiedSnap = clip
                }
                if let snap = copiedSnap {
                    store.saveSidecar(for: id, overrideRecipe: snap)
                }
                if self.autoSelectNewCapture {
                    store.selectAsset(asset)
                }
                self.statusMessage = "Imported & Ready • " + url.lastPathComponent
            }
        }
    }
}
