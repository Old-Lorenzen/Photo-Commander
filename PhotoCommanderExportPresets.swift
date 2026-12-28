import SwiftUI
import Photos
import CoreImage
import ImageIO
import UniformTypeIdentifiers
import AppKit

enum ExportResizeMode: String, CaseIterable, Codable, Identifiable {
    case original = "Original Size"
    case fitLongEdge = "Fit Long Edge (px)"
    case scalePercent = "Scale Percentage (%)"
    var id: String { rawValue }
}

enum ExportSubfolderMode: String, CaseIterable, Codable, Identifiable {
    case none = "None (Single Folder)"
    case captureDate = "Capture Date (YYYY-MM-DD)"
    case fileFormat = "File Format (JPG / TIFF / PNG)"
    var id: String { rawValue }
}

enum WatermarkType: String, CaseIterable, Codable, Identifiable {
    case none = "No Watermark"
    case text = "Text Watermark"
    case imageLogo = "PNG Logo Watermark"
    var id: String { rawValue }
}

enum WatermarkAnchor: String, CaseIterable, Codable, Identifiable {
    case topLeft = "Top Left"
    case topCenter = "Top Center"
    case topRight = "Top Right"
    case centerLeft = "Center Left"
    case center = "Center"
    case centerRight = "Center Right"
    case bottomLeft = "Bottom Left"
    case bottomCenter = "Bottom Center"
    case bottomRight = "Bottom Right"
    var id: String { rawValue }
}

struct PhotoCommanderExportPreset: Identifiable, Codable, Equatable {
    var id: UUID = UUID()
    var name: String
    var formatRaw: String // "JPEG", "TIFF", "PNG"
    var jpegQuality: Double
    var useDisplayP3: Bool
    var dpi: Int
    var resizeMode: ExportResizeMode
    var maxLongEdge: Int
    var scalePercent: Double
    var stripGPS: Bool

    var namingTemplate: String
    var customNameToken: String
    var sequenceStart: Int
    var subfolderMode: ExportSubfolderMode

    var watermarkType: WatermarkType
    var watermarkText: String
    var watermarkLogoPath: String
    var watermarkAnchor: WatermarkAnchor
    var watermarkOpacity: Double
    var watermarkScalePercent: Double
    var watermarkMarginPercent: Double
    var watermarkColorHex: String
    var watermarkShadow: Bool

    var exportFormat: PhotoCommanderExportFormat {
        if let exact = PhotoCommanderExportFormat(rawValue: formatRaw) { return exact }
        switch formatRaw.uppercased() {
        case "JPEG", "JPG": return .jpeg
        case "TIFF", "TIF": return .tiff
        case "PNG": return .png
        default: return .jpeg
        }
    }

    static let builtInDefaults: [PhotoCommanderExportPreset] = [
        PhotoCommanderExportPreset(
            name: "Original – JPEG 92% (Display P3)",
            formatRaw: "JPG", jpegQuality: 0.92, useDisplayP3: true, dpi: 300,
            resizeMode: .original, maxLongEdge: 2048, scalePercent: 100, stripGPS: false,
            namingTemplate: "{OriginalName}", customNameToken: "Export", sequenceStart: 1,
            subfolderMode: .none,
            watermarkType: .none, watermarkText: "© Photo Commander", watermarkLogoPath: "",
            watermarkAnchor: .bottomRight, watermarkOpacity: 0.72, watermarkScalePercent: 3.5,
            watermarkMarginPercent: 3.0, watermarkColorHex: "#FFFFFF", watermarkShadow: true
        ),
        PhotoCommanderExportPreset(
            name: "Web & Social (2048px, sRGB)",
            formatRaw: "JPG", jpegQuality: 0.85, useDisplayP3: false, dpi: 72,
            resizeMode: .fitLongEdge, maxLongEdge: 2048, scalePercent: 100, stripGPS: true,
            namingTemplate: "{Date}_{OriginalName}", customNameToken: "Web", sequenceStart: 1,
            subfolderMode: .none,
            watermarkType: .none, watermarkText: "© Photo Commander", watermarkLogoPath: "",
            watermarkAnchor: .bottomRight, watermarkOpacity: 0.65, watermarkScalePercent: 3.2,
            watermarkMarginPercent: 2.5, watermarkColorHex: "#FFFFFF", watermarkShadow: true
        ),
        PhotoCommanderExportPreset(
            name: "Client Proofing (1600px + Watermark)",
            formatRaw: "JPG", jpegQuality: 0.82, useDisplayP3: false, dpi: 150,
            resizeMode: .fitLongEdge, maxLongEdge: 1600, scalePercent: 100, stripGPS: true,
            namingTemplate: "{Custom}_{Sequence}_{OriginalName}", customNameToken: "Proof", sequenceStart: 1,
            subfolderMode: .none,
            watermarkType: .text, watermarkText: "© PROOF — DO NOT COPY", watermarkLogoPath: "",
            watermarkAnchor: .bottomRight, watermarkOpacity: 0.78, watermarkScalePercent: 4.0,
            watermarkMarginPercent: 3.0, watermarkColorHex: "#FFFFFF", watermarkShadow: true
        ),
        PhotoCommanderExportPreset(
            name: "Print Master (Full Res TIFF 16-bit)",
            formatRaw: "TIFF (16-bit)", jpegQuality: 1.0, useDisplayP3: true, dpi: 300,
            resizeMode: .original, maxLongEdge: 4000, scalePercent: 100, stripGPS: false,
            namingTemplate: "{Date}_{OriginalName}_Master", customNameToken: "Master", sequenceStart: 1,
            subfolderMode: .none,
            watermarkType: .none, watermarkText: "", watermarkLogoPath: "",
            watermarkAnchor: .bottomRight, watermarkOpacity: 0.75, watermarkScalePercent: 3.0,
            watermarkMarginPercent: 3.0, watermarkColorHex: "#FFFFFF", watermarkShadow: true
        )
    ]
}

@MainActor
final class ExportPresetStore: ObservableObject {
    static let shared = ExportPresetStore()
    @Published var presets: [PhotoCommanderExportPreset] = []
    @Published var activePreset: PhotoCommanderExportPreset = PhotoCommanderExportPreset.builtInDefaults[0]
    private let fileURL: URL

    private init() {
        let dir = FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent("PhotoCommander", isDirectory: true)
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        self.fileURL = dir.appendingPathComponent("export_presets.json")
        load()
    }

    func load() {
        if let data = try? Data(contentsOf: fileURL),
           let decoded = try? JSONDecoder().decode([PhotoCommanderExportPreset].self, from: data),
           !decoded.isEmpty {
            presets = decoded
        } else {
            presets = PhotoCommanderExportPreset.builtInDefaults
        }
        activePreset = presets[0]
    }

    func save() {
        if let data = try? JSONEncoder().encode(presets) {
            try? data.write(to: fileURL, options: .atomic)
        }
    }

    func saveCurrentAsNewPreset(named name: String) {
        let clean = name.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !clean.isEmpty else { return }
        var copy = activePreset
        copy.id = UUID()
        copy.name = clean
        presets.append(copy)
        activePreset = copy
        save()
    }

    func deletePreset(_ preset: PhotoCommanderExportPreset) {
        guard presets.count > 1 else { return }
        presets.removeAll { $0.id == preset.id }
        if activePreset.id == preset.id { activePreset = presets[0] }
        save()
    }
}

enum PhotoCommanderWatermarkCompositor {
    static func formatFilename(preset: PhotoCommanderExportPreset, originalStem: String, date: Date?, index: Int) -> String {
        let df = DateFormatter()
        df.dateFormat = "yyyy-MM-dd"
        let dateStr = df.string(from: date ?? Date())
        let yf = DateFormatter()
        yf.dateFormat = "yyyy"
        let yearStr = yf.string(from: date ?? Date())
        let seqStr = String(format: "%03d", preset.sequenceStart + index)

        var out = preset.namingTemplate
        out = out.replacingOccurrences(of: "{OriginalName}", with: originalStem.isEmpty ? "Photo" : originalStem)
        out = out.replacingOccurrences(of: "{Date}", with: dateStr)
        out = out.replacingOccurrences(of: "{Year}", with: yearStr)
        out = out.replacingOccurrences(of: "{Sequence}", with: seqStr)
        out = out.replacingOccurrences(of: "{Custom}", with: preset.customNameToken.isEmpty ? "Export" : preset.customNameToken)

        let sanitized = out.replacingOccurrences(of: "/", with: "-").trimmingCharacters(in: .whitespacesAndNewlines)
        return sanitized.isEmpty ? "PhotoComandor_Export_\(seqStr)" : sanitized
    }

    static func applyResizeAndWatermark(to cgImage: CGImage, preset: PhotoCommanderExportPreset, colorSpace: CGColorSpace) -> CGImage {
        let srcW = CGFloat(cgImage.width)
        let srcH = CGFloat(cgImage.height)
        guard srcW > 0, srcH > 0 else { return cgImage }

        var targetW = srcW
        var targetH = srcH
        switch preset.resizeMode {
        case .original:
            break
        case .fitLongEdge:
            let limit = CGFloat(max(200, preset.maxLongEdge))
            let longSide = max(srcW, srcH)
            if longSide > limit {
                let ratio = limit / longSide
                targetW = (srcW * ratio).rounded()
                targetH = (srcH * ratio).rounded()
            }
        case .scalePercent:
            let s = CGFloat(max(10, min(100, preset.scalePercent))) / 100.0
            targetW = max(64, (srcW * s).rounded())
            targetH = max(64, (srcH * s).rounded())
        }

        let needsResize = (Int(targetW) != Int(srcW) || Int(targetH) != Int(srcH))
        let needsWatermark = (preset.watermarkType != .none && preset.watermarkOpacity > 0.01)
        guard needsResize || needsWatermark else { return cgImage }

        let w = Int(targetW)
        let h = Int(targetH)
        let bpc = (cgImage.bitsPerComponent == 16) ? 16 : 8
        let bmpInfo: UInt32 = (bpc == 16)
            ? (CGImageAlphaInfo.premultipliedLast.rawValue | CGImageByteOrderInfo.order16Host.rawValue)
            : CGImageAlphaInfo.premultipliedLast.rawValue
        guard let ctx = CGContext(
            data: nil,
            width: w,
            height: h,
            bitsPerComponent: bpc,
            bytesPerRow: 0,
            space: colorSpace,
            bitmapInfo: bmpInfo
        ) else { return cgImage }

        ctx.interpolationQuality = .high
        ctx.draw(cgImage, in: CGRect(x: 0, y: 0, width: targetW, height: targetH))

        if needsWatermark {
            drawWatermark(in: ctx, canvasSize: CGSize(width: targetW, height: targetH), preset: preset)
        }
        return ctx.makeImage() ?? cgImage
    }

    static func drawWatermark(in ctx: CGContext, canvasSize: CGSize, preset: PhotoCommanderExportPreset) {
        let minDim = min(canvasSize.width, canvasSize.height)
        let margin = minDim * CGFloat(preset.watermarkMarginPercent / 100.0)
        let alpha = CGFloat(max(0.05, min(1.0, preset.watermarkOpacity)))

        ctx.saveGState()
        ctx.setAlpha(alpha)

        if preset.watermarkType == .text {
            let text = preset.watermarkText.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !text.isEmpty else { ctx.restoreGState(); return }
            let fontSize = max(12.0, minDim * CGFloat(preset.watermarkScalePercent / 100.0))
            let font = NSFont.systemFont(ofSize: fontSize, weight: .semibold)
            let color = nsColor(fromHex: preset.watermarkColorHex)
            var attrs: [NSAttributedString.Key: Any] = [
                .font: font,
                .foregroundColor: color
            ]
            if preset.watermarkShadow {
                let sh = NSShadow()
                sh.shadowColor = NSColor.black.withAlphaComponent(0.75)
                sh.shadowOffset = NSSize(width: 0, height: -max(1.5, fontSize * 0.06))
                sh.shadowBlurRadius = max(2.0, fontSize * 0.14)
                attrs[.shadow] = sh
            }
            let attrStr = NSAttributedString(string: text, attributes: attrs)
            let strSize = attrStr.size()
            let origin = anchorOrigin(anchor: preset.watermarkAnchor, itemSize: strSize, canvasSize: canvasSize, margin: margin)

            NSGraphicsContext.saveGraphicsState()
            NSGraphicsContext.current = NSGraphicsContext(cgContext: ctx, flipped: false)
            attrStr.draw(at: origin)
            NSGraphicsContext.restoreGraphicsState()
        } else if preset.watermarkType == .imageLogo, !preset.watermarkLogoPath.isEmpty {
            let url = URL(fileURLWithPath: preset.watermarkLogoPath)
            if let logoImg = NSImage(contentsOf: url) {
                var r = CGRect(origin: .zero, size: logoImg.size)
                if let logoCG = logoImg.cgImage(forProposedRect: &r, context: nil, hints: nil), logoCG.width > 0 {
                    let targetW = max(24.0, canvasSize.width * CGFloat(preset.watermarkScalePercent * 3.0 / 100.0))
                    let ratio = CGFloat(logoCG.height) / CGFloat(logoCG.width)
                    let itemSize = CGSize(width: targetW, height: targetW * ratio)
                    let origin = anchorOrigin(anchor: preset.watermarkAnchor, itemSize: itemSize, canvasSize: canvasSize, margin: margin)
                    ctx.draw(logoCG, in: CGRect(origin: origin, size: itemSize))
                }
            }
        }
        ctx.restoreGState()
    }

    private static func anchorOrigin(anchor: WatermarkAnchor, itemSize: CGSize, canvasSize: CGSize, margin: CGFloat) -> CGPoint {
        let x: CGFloat
        switch anchor {
        case .topLeft, .centerLeft, .bottomLeft:
            x = margin
        case .topCenter, .center, .bottomCenter:
            x = (canvasSize.width - itemSize.width) * 0.5
        case .topRight, .centerRight, .bottomRight:
            x = max(margin, canvasSize.width - itemSize.width - margin)
        }

        // CoreGraphics origin (0,0) is bottom-left
        let y: CGFloat
        switch anchor {
        case .bottomLeft, .bottomCenter, .bottomRight:
            y = margin
        case .centerLeft, .center, .centerRight:
            y = (canvasSize.height - itemSize.height) * 0.5
        case .topLeft, .topCenter, .topRight:
            y = max(margin, canvasSize.height - itemSize.height - margin)
        }
        return CGPoint(x: x, y: y)
    }

    static func nsColor(fromHex hex: String) -> NSColor {
        let clean = hex.trimmingCharacters(in: CharacterSet.alphanumerics.inverted)
        var int: UInt64 = 0
        Scanner(string: clean).scanHexInt64(&int)
        let r = CGFloat((int >> 16) & 0xFF) / 255.0
        let g = CGFloat((int >> 8) & 0xFF) / 255.0
        let b = CGFloat(int & 0xFF) / 255.0
        return NSColor(calibratedRed: r, green: g, blue: b, alpha: 1.0)
    }

    static func renderPreviewSample(baseImage: NSImage, preset: PhotoCommanderExportPreset) -> NSImage {
        var r = CGRect(origin: .zero, size: baseImage.size)
        guard let cg = baseImage.cgImage(forProposedRect: &r, context: nil, hints: nil) else { return baseImage }
        let cs = CGColorSpaceCreateDeviceRGB()
        var previewPreset = preset
        previewPreset.resizeMode = .fitLongEdge
        previewPreset.maxLongEdge = 900
        let outCG = applyResizeAndWatermark(to: cg, preset: previewPreset, colorSpace: cs)
        return NSImage(cgImage: outCG, size: NSSize(width: outCG.width, height: outCG.height))
    }
}

struct PhotoCommanderExportPresetsSheet: View {
    @ObservedObject var store: LibraryStore
    let assets: [PHAsset]
    var onClose: () -> Void

    @StateObject private var presetStore = ExportPresetStore.shared
    @State private var sampleBaseImage: NSImage? = nil
    @State private var newPresetName: String = ""
    @State private var showSavePresetField: Bool = false
    @State private var isExporting: Bool = false
    @State private var exportProgress: Double = 0.0

    var body: some View {
        VStack(spacing: 0) {
            HStack {
                Image(systemName: "square.and.arrow.up.on.square").foregroundColor(.orange)
                Text("Export Studio — \(assets.count) \(assets.count == 1 ? "photo" : "photos")")
                    .font(.system(size: 14, weight: .bold))
                Spacer()
                Button(action: onClose) {
                    Image(systemName: "xmark.circle.fill").foregroundColor(.secondary).font(.system(size: 16))
                }.buttonStyle(.plain)
            }
            .padding(.horizontal, 18).padding(.vertical, 12)
            .background(Color(red: 0.15, green: 0.16, blue: 0.18))

            Divider()

            HStack(spacing: 0) {
                // Left: Saved Presets List + Live Watermark Preview
                VStack(alignment: .leading, spacing: 10) {
                    Text("EXPORT PRESETS").font(.system(size: 10, weight: .bold)).foregroundColor(.secondary)
                    ScrollView {
                        VStack(spacing: 4) {
                            ForEach(presetStore.presets) { p in
                                HStack {
                                    Text(p.name).font(.system(size: 12, weight: presetStore.activePreset.id == p.id ? .semibold : .regular)).lineLimit(1)
                                    Spacer()
                                    if presetStore.activePreset.id == p.id {
                                        Image(systemName: "checkmark").font(.system(size: 10, weight: .bold)).foregroundColor(.orange)
                                    }
                                }
                                .padding(.horizontal, 10).padding(.vertical, 7)
                                .background(presetStore.activePreset.id == p.id ? Color.orange.opacity(0.18) : Color.white.opacity(0.04), in: RoundedRectangle(cornerRadius: 6))
                                .contentShape(Rectangle())
                                .onTapGesture { presetStore.activePreset = p }
                            }
                        }
                    }
                    .frame(maxHeight: 175)

                    HStack(spacing: 6) {
                        Button("+ Save as Preset") {
                            newPresetName = ""
                            showSavePresetField.toggle()
                        }.controlSize(.small)
                        if presetStore.presets.count > 1 {
                            Button("Delete") {
                                presetStore.deletePreset(presetStore.activePreset)
                            }.controlSize(.small).foregroundColor(.red)
                        }
                    }

                    if showSavePresetField {
                        HStack(spacing: 6) {
                            TextField("Preset navn...", text: $newPresetName).textFieldStyle(.roundedBorder).font(.system(size: 11))
                            Button("Save") {
                                presetStore.saveCurrentAsNewPreset(named: newPresetName)
                                showSavePresetField = false
                            }.buttonStyle(.borderedProminent).tint(.orange).controlSize(.small)
                        }
                    }

                    Divider()
                    Text("LIVE PREVIEW & WATERMARK").font(.system(size: 10, weight: .bold)).foregroundColor(.secondary)
                    ZStack {
                        Color.black.opacity(0.6)
                        if let base = sampleBaseImage {
                            let rendered = PhotoCommanderWatermarkCompositor.renderPreviewSample(baseImage: base, preset: presetStore.activePreset)
                            Image(nsImage: rendered).resizable().scaledToFit().padding(8)
                        } else {
                            ProgressView().controlSize(.small)
                        }
                    }
                    .frame(height: 195)
                    .clipShape(RoundedRectangle(cornerRadius: 8))
                    .overlay(RoundedRectangle(cornerRadius: 8).stroke(Color.white.opacity(0.15), lineWidth: 0.8))

                    let exampleStem = assets.first.map { (store.customDisplayName(for: $0) as NSString).deletingPathExtension } ?? "IMG_001"
                    let previewFilename = PhotoCommanderWatermarkCompositor.formatFilename(preset: presetStore.activePreset, originalStem: exampleStem, date: assets.first?.creationDate, index: 0)
                    let ext = presetStore.activePreset.exportFormat == .jpeg ? "jpg" : (presetStore.activePreset.exportFormat == .tiff ? "tiff" : "png")
                    Text("Filename: \(previewFilename).\(ext)")
                        .font(.system(size: 11, design: .monospaced))
                        .foregroundColor(.orange)
                        .lineLimit(1)
                }
                .padding(14)
                .frame(width: 285)
                .background(Color(red: 0.13, green: 0.14, blue: 0.16))

                Divider()

                // Right: Format, Naming, Sizing & Watermark Inspector
                exportSettingsForm
            }

            Divider()

            HStack {
                if isExporting {
                    ProgressView(value: exportProgress).progressViewStyle(.linear).tint(.orange).frame(width: 220)
                    Text("Exporting (\(Int(exportProgress * 100))%)…").font(.system(size: 12)).foregroundColor(.secondary)
                }
                Spacer()
                Button("Cancel", action: onClose).keyboardShortcut(.cancelAction)
                Button(action: runExportBatch) {
                    Label("Export \(assets.count) \(assets.count == 1 ? "photo" : "photos")…", systemImage: "square.and.arrow.up")
                        .font(.system(size: 12, weight: .semibold))
                }
                .buttonStyle(.borderedProminent)
                .tint(.orange)
                .disabled(isExporting || assets.isEmpty)
            }
            .padding(.horizontal, 18).padding(.vertical, 12)
            .background(Color(red: 0.15, green: 0.16, blue: 0.18))
        }
        .frame(width: 780, height: 590)
        .onAppear { loadSamplePreview() }
    }

    private var exportSettingsForm: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 14) {
                Group {
                    Text("FILE FORMAT & COLOR SPACE").font(.system(size: 10, weight: .bold)).foregroundColor(.secondary)
                    HStack(spacing: 12) {
                        Picker("Format", selection: $presetStore.activePreset.formatRaw) {
                            Text("JPEG").tag("JPG")
                            Text("TIFF (16-bit)").tag("TIFF (16-bit)")
                            Text("PNG").tag("PNG")
                        }.frame(width: 210)
                        Picker("DPI", selection: $presetStore.activePreset.dpi) {
                            Text("72 DPI").tag(72)
                            Text("150 DPI").tag(150)
                            Text("300 DPI").tag(300)
                        }.frame(width: 150)
                    }
                    if presetStore.activePreset.exportFormat == .jpeg {
                        HStack {
                            Text("JPEG Quality").font(.system(size: 12))
                            Slider(value: $presetStore.activePreset.jpegQuality, in: 0.4...1.0, step: 0.02)
                            Text("\(Int(presetStore.activePreset.jpegQuality * 100))%").font(.system(size: 11)).frame(width: 36)
                        }
                    }
                    HStack(spacing: 18) {
                        Toggle("Display P3 color space", isOn: $presetStore.activePreset.useDisplayP3).font(.system(size: 12))
                        Toggle("Strip GPS location", isOn: $presetStore.activePreset.stripGPS).font(.system(size: 12))
                    }
                }

                Divider()

                Group {
                    Text("SIZE & SCALING").font(.system(size: 10, weight: .bold)).foregroundColor(.secondary)
                    Picker("Scaling", selection: $presetStore.activePreset.resizeMode) {
                        ForEach(ExportResizeMode.allCases) { m in Text(m.rawValue).tag(m) }
                    }.font(.system(size: 12))

                    if presetStore.activePreset.resizeMode == .fitLongEdge {
                        HStack {
                            Text("Max longest edge").font(.system(size: 12))
                            TextField("2048", value: $presetStore.activePreset.maxLongEdge, format: .number)
                                .textFieldStyle(.roundedBorder).frame(width: 85)
                            Text("px").font(.system(size: 11)).foregroundColor(.secondary)
                        }
                    } else if presetStore.activePreset.resizeMode == .scalePercent {
                        HStack {
                            Text("Percent").font(.system(size: 12))
                            Slider(value: $presetStore.activePreset.scalePercent, in: 10...100, step: 5)
                            Text("\(Int(presetStore.activePreset.scalePercent))%").font(.system(size: 11)).frame(width: 38)
                        }
                    }
                }

                Divider()

                Group {
                    Text("FILENAME & SUBFOLDERS").font(.system(size: 10, weight: .bold)).foregroundColor(.secondary)
                    TextField("Template: {OriginalName}, {Date}, {Sequence}, {Custom}", text: $presetStore.activePreset.namingTemplate)
                        .textFieldStyle(.roundedBorder).font(.system(size: 12))
                    HStack(spacing: 6) {
                        ForEach(["{OriginalName}", "{Date}", "{Year}", "{Sequence}", "{Custom}"], id: \.self) { tok in
                            Button(tok) { presetStore.activePreset.namingTemplate += tok }
                                .buttonStyle(.bordered).controlSize(.mini)
                        }
                    }
                    HStack(spacing: 12) {
                        TextField("Custom text", text: $presetStore.activePreset.customNameToken).textFieldStyle(.roundedBorder).font(.system(size: 12))
                        Picker("Subfolder", selection: $presetStore.activePreset.subfolderMode) {
                            ForEach(ExportSubfolderMode.allCases) { sm in Text(sm.rawValue).tag(sm) }
                        }.font(.system(size: 12))
                    }
                }

                Divider()

                Group {
                    Text("WATERMARK (TEXT OR PNG LOGO)").font(.system(size: 10, weight: .bold)).foregroundColor(.secondary)
                    Picker("Type", selection: $presetStore.activePreset.watermarkType) {
                        ForEach(WatermarkType.allCases) { wt in Text(wt.rawValue).tag(wt) }
                    }.pickerStyle(.segmented)

                    if presetStore.activePreset.watermarkType == .text {
                        HStack(spacing: 10) {
                            TextField("Watermark text", text: $presetStore.activePreset.watermarkText)
                                .textFieldStyle(.roundedBorder).font(.system(size: 12))
                            Picker("Color", selection: $presetStore.activePreset.watermarkColorHex) {
                                Text("White").tag("#FFFFFF")
                                Text("Black").tag("#111111")
                                Text("Gold").tag("#F5C451")
                            }.frame(width: 100)
                        }
                        Toggle("Soft drop shadow behind text", isOn: $presetStore.activePreset.watermarkShadow).font(.system(size: 12))
                    } else if presetStore.activePreset.watermarkType == .imageLogo {
                        HStack {
                            Text(presetStore.activePreset.watermarkLogoPath.isEmpty ? "No PNG selected" : URL(fileURLWithPath: presetStore.activePreset.watermarkLogoPath).lastPathComponent)
                                .font(.system(size: 11)).foregroundColor(.secondary).lineLimit(1)
                            Spacer()
                            Button("Choose PNG Logo…") { pickWatermarkLogo() }.controlSize(.small)
                        }
                    }

                    if presetStore.activePreset.watermarkType != .none {
                        Picker("Position", selection: $presetStore.activePreset.watermarkAnchor) {
                            ForEach(WatermarkAnchor.allCases) { a in Text(a.rawValue).tag(a) }
                        }.font(.system(size: 12))

                        HStack {
                            Text("Opacity").font(.system(size: 11))
                            Slider(value: $presetStore.activePreset.watermarkOpacity, in: 0.1...1.0)
                            Text("\(Int(presetStore.activePreset.watermarkOpacity * 100))%").font(.system(size: 11)).frame(width: 36)
                        }
                        HStack {
                            Text("Size").font(.system(size: 11))
                            Slider(value: $presetStore.activePreset.watermarkScalePercent, in: 1.5...10.0)
                            Text(String(format: "%.1f%%", presetStore.activePreset.watermarkScalePercent)).font(.system(size: 11)).frame(width: 38)
                        }
                    }
                }
            }
            .padding(16)
        }
    }

    private func loadSamplePreview() {
        guard let first = assets.first else { return }
        let rec = (first.localIdentifier == store.selectedAsset?.localIdentifier) ? store.recipe : (store.loadSidecar(for: first.localIdentifier) ?? EditRecipe())
        let opts = PHImageRequestOptions()
        opts.version = (rec != EditRecipe()) ? .unadjusted : .current
        opts.deliveryMode = .highQualityFormat
        opts.resizeMode = .fast
        PHImageManager.default().requestImage(for: first, targetSize: CGSize(width: 900, height: 900), contentMode: .aspectFit, options: opts) { img, _ in
            guard let img = img else { return }
            var _r = CGRect(origin: .zero, size: img.size)
            if rec != EditRecipe(), let _cg = img.cgImage(forProposedRect: &_r, context: nil, hints: nil) {
                let ci = CIImage(cgImage: _cg)
                let (mergedRec, _) = store.mergedRecipeWithGcLight(rec)
                let filtered = store.applyGcLensCorrection(to: store.applyFilters(to: ci, recipe: mergedRec, masterURL: nil), recipe: rec, exifLens: "", settingsText: "")
                let rep = NSCIImageRep(ciImage: filtered)
                let out = NSImage(size: rep.size)
                out.addRepresentation(rep)
                DispatchQueue.main.async { self.sampleBaseImage = out }
            } else {
                DispatchQueue.main.async { self.sampleBaseImage = img }
            }
        }
    }

    private func pickWatermarkLogo() {
        let panel = NSOpenPanel()
        panel.allowedContentTypes = [.png, .image]
        panel.allowsMultipleSelection = false
        if panel.runModal() == .OK, let url = panel.url {
            presetStore.activePreset.watermarkLogoPath = url.path
        }
    }

    private func runExportBatch() {
        let panel = NSOpenPanel()
        panel.title = "Select export destination folder"
        panel.prompt = "Export Here"
        panel.canChooseFiles = false
        panel.canChooseDirectories = true
        panel.canCreateDirectories = true
        guard panel.runModal() == .OK, let rootFolder = panel.url else { return }

        let preset = presetStore.activePreset
        presetStore.save()
        isExporting = true
        exportProgress = 0.02

        let colorSpace = preset.useDisplayP3
            ? (CGColorSpace(name: CGColorSpace.displayP3) ?? CGColorSpaceCreateDeviceRGB())
            : (CGColorSpace(name: CGColorSpace.sRGB) ?? CGColorSpaceCreateDeviceRGB())
        let ext = preset.exportFormat == .jpeg ? "jpg" : (preset.exportFormat == .tiff ? "tiff" : "png")
        let utTypeID = (preset.exportFormat == .jpeg ? UTType.jpeg.identifier : (preset.exportFormat == .tiff ? UTType.tiff.identifier : UTType.png.identifier)) as CFString

        Task { @MainActor in
            var exportedCount = 0
            var skippedCount = 0
            let fm = FileManager.default
            for (idx, asset) in assets.enumerated() {
                exportProgress = Double(idx) / Double(max(1, assets.count))
                let rawName = store.customDisplayName(for: asset)
                let stem = (rawName as NSString).deletingPathExtension
                let formattedStem = PhotoCommanderWatermarkCompositor.formatFilename(preset: preset, originalStem: stem, date: asset.creationDate, index: idx)

                var targetDir = rootFolder
                if preset.subfolderMode == .captureDate {
                    let df = DateFormatter(); df.dateFormat = "yyyy-MM-dd"
                    targetDir = rootFolder.appendingPathComponent(df.string(from: asset.creationDate ?? Date()), isDirectory: true)
                    try? fm.createDirectory(at: targetDir, withIntermediateDirectories: true)
                } else if preset.subfolderMode == .fileFormat {
                    targetDir = rootFolder.appendingPathComponent(ext.uppercased(), isDirectory: true)
                    try? fm.createDirectory(at: targetDir, withIntermediateDirectories: true)
                }

                // Never overwrite an existing file; pick a unique suffix instead.
                var destURL = targetDir.appendingPathComponent("\(formattedStem).\(ext)")
                var suffix = 2
                while fm.fileExists(atPath: destURL.path) {
                    destURL = targetDir.appendingPathComponent("\(formattedStem)_\(suffix).\(ext)")
                    suffix += 1
                }
                let rec = (asset.localIdentifier == store.selectedAsset?.localIdentifier) ? store.recipe : (store.loadSidecar(for: asset.localIdentifier) ?? EditRecipe())

                let ok = await exportSingleAsset(asset, recipe: rec, preset: preset, to: destURL, utType: utTypeID, colorSpace: colorSpace)
                if ok { exportedCount += 1 } else { skippedCount += 1 }
            }
            self.isExporting = false
            store.statusText = skippedCount > 0
                ? "Exported \(exportedCount)/\(assets.count) photos (\(preset.name)); \(skippedCount) cloud-only/failed skipped"
                : "Exported \(exportedCount)/\(assets.count) photos (\(preset.name))"
            NSWorkspace.shared.activateFileViewerSelecting([rootFolder])
            onClose()
        }
    }

    private func exportSingleAsset(_ asset: PHAsset, recipe: EditRecipe, preset: PhotoCommanderExportPreset, to url: URL, utType: CFString, colorSpace: CGColorSpace) async -> Bool {
        await withCheckedContinuation { cont in
            let req = PHContentEditingInputRequestOptions()
            // Never force-download a cloud-only original during export.
            req.isNetworkAccessAllowed = false
            req.canHandleAdjustmentData = { $0.formatIdentifier == "com.local.ApertureStudio" }
            asset.requestContentEditingInput(with: req) { input, _ in
                guard let masterURL = input?.fullSizeImageURL else {
                    cont.resume(returning: false); return
                }
                var effRecipe = recipe
                if effRecipe == EditRecipe(), let adj = input?.adjustmentData, adj.formatIdentifier == "com.local.ApertureStudio",
                   let decoded = store.decodeEditRecipeSafely(from: adj.data) {
                    effRecipe = decoded
                }
                guard let fullCI = store.loadSourceImage(from: masterURL, recipe: effRecipe) else {
                    cont.resume(returning: false); return
                }
                let filtered = store.renderFullEditedCIImage(fullCI: fullCI, effURL: masterURL, recipe: effRecipe, assetID: asset.localIdentifier, longEdge: 0, sixteenBit: (preset.exportFormat == .tiff), displayP3: preset.useDisplayP3)
                let safeExt = filtered.extent.integral
                let fmt: CIFormat = (preset.exportFormat == .tiff) ? .RGBA16 : .RGBA8
                guard let baseCG = store.ciContext.createCGImage(filtered.cropped(to: safeExt), from: safeExt, format: fmt, colorSpace: colorSpace) else {
                    cont.resume(returning: false); return
                }
                let finalCG = PhotoCommanderWatermarkCompositor.applyResizeAndWatermark(to: baseCG, preset: preset, colorSpace: colorSpace)
                guard let dest = CGImageDestinationCreateWithURL(url as CFURL, utType, 1, nil) else {
                    cont.resume(returning: false); return
                }
                var props: [CFString: Any] = [:]
                if let src = CGImageSourceCreateWithURL(masterURL as CFURL, nil),
                   let rawProps = CGImageSourceCopyPropertiesAtIndex(src, 0, nil) as? [CFString: Any] {
                    props = rawProps
                    props.removeValue(forKey: kCGImagePropertyOrientation)
                    props.removeValue(forKey: kCGImagePropertyPixelWidth)
                    props.removeValue(forKey: kCGImagePropertyPixelHeight)
                    if var tiff = props[kCGImagePropertyTIFFDictionary] as? [CFString: Any] {
                        tiff.removeValue(forKey: kCGImagePropertyTIFFOrientation)
                        props[kCGImagePropertyTIFFDictionary] = tiff
                    }
                }
                props[kCGImagePropertyDPIWidth] = preset.dpi
                props[kCGImagePropertyDPIHeight] = preset.dpi
                if preset.stripGPS {
                    props.removeValue(forKey: kCGImagePropertyGPSDictionary)
                }
                if preset.exportFormat == .jpeg {
                    props[kCGImageDestinationLossyCompressionQuality] = preset.jpegQuality
                }
                CGImageDestinationAddImage(dest, finalCG, props as CFDictionary)
                cont.resume(returning: CGImageDestinationFinalize(dest))
            }
        }
    }
}
