import SwiftUI
import AppKit

struct PhotoComandorToneCurveView: View {
    @Binding var curves: RenderEdit.GcCurves
    var histogramImage: NSImage? = nil
    var onInteractive: () -> Void
    var onCommit: () -> Void

    @State private var mode: PhotoComandorCurveMode = .parametric
    @State private var selectedPointIndex: Int?
    @State private var isPickingTAT: Bool = false

    private var activePoints: [[Double]] {
        switch mode {
        case .parametric, .rgb: return curves.rgb
        case .red:   return curves.red
        case .green: return curves.green
        case .blue:  return curves.blue
        }
    }

    private func setActivePoints(_ pts: [[Double]]) {
        let sorted = pts.sorted { $0[0] < $1[0] }
        switch mode {
        case .parametric, .rgb: curves.rgb = sorted
        case .red:   curves.red = sorted
        case .green: curves.green = sorted
        case .blue:  curves.blue = sorted
        }
    }

    var body: some View {
        VStack(spacing: 8) {
            HStack(spacing: 6) {
                Button(action: sampleToneWithTAT) {
                    Image(systemName: "target")
                        .font(.system(size: 12, weight: .medium))
                        .foregroundColor(isPickingTAT ? .orange : .white.opacity(0.75))
                        .frame(width: 22, height: 22)
                        .background(isPickingTAT ? Color.orange.opacity(0.2) : Color.white.opacity(0.06), in: RoundedRectangle(cornerRadius: 4))
                }
                .buttonStyle(.plain)
                .help("Targeted Adjustment Tool: Sample tone from photo")

                Picker("Channel", selection: $mode) {
                    ForEach(PhotoComandorCurveMode.allCases) { m in
                        Text(m.rawValue).tag(m)
                    }
                }
                .pickerStyle(.segmented)
                .controlSize(.mini)
                .onChange(of: mode) { _ in selectedPointIndex = nil }
            }

            PhotoComandorToneCurveCanvas(
                curves: $curves,
                mode: mode,
                histogramImage: histogramImage,
                selectedPointIndex: $selectedPointIndex,
                onInteractive: onInteractive,
                onCommit: onCommit
            )

            if mode != .parametric {
                HStack(spacing: 8) {
                    if let idx = selectedPointIndex, idx < activePoints.count {
                        let inVal = Int(round(activePoints[idx][0] * 100))
                        let outVal = Int(round(activePoints[idx][1] * 100))
                        Text("In: \(inVal)%  Out: \(outVal)%")
                            .font(.system(size: 10.5, design: .monospaced))
                            .foregroundColor(.white.opacity(0.8))

                        Spacer()

                        if idx > 0 && idx < activePoints.count - 1 {
                            Button(action: deleteSelectedPoint) {
                                Image(systemName: "trash")
                                    .font(.system(size: 10.5))
                                    .foregroundColor(.white.opacity(0.75))
                            }
                            .buttonStyle(.plain)
                        }
                    } else {
                        Text("Click curve to add • Double-click to remove")
                            .font(.system(size: 10))
                            .foregroundColor(.white.opacity(0.5))
                        Spacer()
                    }

                    Button(action: resetActiveChannel) {
                        Text("Reset \(mode.rawValue)")
                            .font(.system(size: 10, weight: .medium))
                            .foregroundColor(.orange.opacity(0.9))
                    }
                    .buttonStyle(.plain)
                }
                .padding(.horizontal, 2)
            }

            if mode == .parametric {
                ApplePhotosGraySlider(title: "Highlights", value: $curves.parametric.highlights, range: -1...1, defaultValue: 0, onInteractive: onInteractive) { onCommit() }
                ApplePhotosGraySlider(title: "Lights", value: $curves.parametric.lights, range: -1...1, defaultValue: 0, onInteractive: onInteractive) { onCommit() }
                ApplePhotosGraySlider(title: "Darks", value: $curves.parametric.darks, range: -1...1, defaultValue: 0, onInteractive: onInteractive) { onCommit() }
                ApplePhotosGraySlider(title: "Shadows", value: $curves.parametric.shadows, range: -1...1, defaultValue: 0, onInteractive: onInteractive) { onCommit() }
            }

            HStack(spacing: 6) {
                Text("Point Curve:")
                    .font(.system(size: 10.5))
                    .foregroundColor(.white.opacity(0.6))
                Spacer()
                presetButton("Linear") {
                    curves.rgb = [[0, 0], [1, 1]]
                    selectedPointIndex = nil
                    onCommit()
                }
                presetButton("Medium") {
                    curves.enabled = true
                    curves.rgb = [[0, 0], [0.25, 0.21], [0.5, 0.5], [0.75, 0.79], [1, 1]]
                    selectedPointIndex = nil
                    onCommit()
                }
                presetButton("Strong") {
                    curves.enabled = true
                    curves.rgb = [[0, 0], [0.25, 0.17], [0.5, 0.5], [0.75, 0.83], [1, 1]]
                    selectedPointIndex = nil
                    onCommit()
                }
            }
            .padding(.top, 2)
        }
    }

    private func presetButton(_ title: String, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Text(title)
                .font(.system(size: 10, weight: .medium))
                .foregroundColor(.white.opacity(0.8))
                .padding(.horizontal, 6)
                .padding(.vertical, 3)
                .background(Color.white.opacity(0.08), in: RoundedRectangle(cornerRadius: 4))
        }
        .buttonStyle(.plain)
    }

    private func deleteSelectedPoint() {
        guard let idx = selectedPointIndex, idx > 0, idx < activePoints.count - 1 else { return }
        var copy = activePoints
        copy.remove(at: idx)
        selectedPointIndex = nil
        setActivePoints(copy)
        onCommit()
    }

    private func resetActiveChannel() {
        selectedPointIndex = nil
        setActivePoints([[0, 0], [1, 1]])
        onCommit()
    }

    private func sampleToneWithTAT() {
        isPickingTAT = true
        NSColorSampler().show { picked in
            isPickingTAT = false
            guard let rgb = picked?.usingColorSpace(.sRGB) else { return }
            let val: Double
            switch mode {
            case .parametric, .rgb:
                val = 0.2126 * Double(rgb.redComponent) + 0.7152 * Double(rgb.greenComponent) + 0.0722 * Double(rgb.blueComponent)
            case .red:   val = Double(rgb.redComponent)
            case .green: val = Double(rgb.greenComponent)
            case .blue:  val = Double(rgb.blueComponent)
            }
            if mode == .parametric { mode = .rgb }
            let clamped = min(0.96, max(0.04, val))
            var copy = activePoints
            let currentY = PhotoComandorSpline.evaluate(points: copy, at: clamped)
            copy.append([clamped, currentY])
            copy.sort { $0[0] < $1[0] }
            selectedPointIndex = copy.firstIndex(where: { abs($0[0] - clamped) < 1e-5 })
            curves.enabled = true
            setActivePoints(copy)
            onCommit()
        }
    }
}
