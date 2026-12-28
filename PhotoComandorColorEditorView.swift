import SwiftUI
import AppKit

struct PhotoComandorColorEditorView: View {
    @State var selectedTab: PhotoComandorColorTab = .advanced
    @State var ranges: [PhotoComandorColorNode] = []
    @State var selectedRangeID: UUID?
    @State var viewSelectedColorRange: Bool = false
    @State var isPickingColor: Bool = false

    /// Emits updated color ranges, isolation flag, and mapped 8-band HSL mixer values
    var onEditChanged: (([PhotoComandorColorNode], Bool, PhotoComandorColorMixerOutput) -> Void)?

    var activeIndex: Int? {
        guard let id = selectedRangeID else { return nil }
        return ranges.firstIndex(where: { $0.id == id })
    }

    var activeNode: PhotoComandorColorNode? {
        activeIndex.map { ranges[$0] }
    }

    var hasSelection: Bool { activeIndex != nil }

    func binding<T>(_ keyPath: WritableKeyPath<PhotoComandorColorNode, T>, default defaultValue: T) -> Binding<T> {
        Binding(
            get: {
                guard let idx = activeIndex else { return defaultValue }
                return ranges[idx][keyPath: keyPath]
            },
            set: { newValue in
                guard let idx = activeIndex else { return }
                ranges[idx][keyPath: keyPath] = newValue
                notifyChange()
            }
        )
    }

    var body: some View {
        VStack(spacing: 10) {
            tabBar

            HStack {
                Spacer()
                Button(action: addDefaultSampleRange) {
                    Image(systemName: "viewfinder")
                        .font(.system(size: 13))
                        .foregroundColor(.white.opacity(0.75))
                }
                .buttonStyle(.plain)
                .help("Sample color range (Option-drag wheel to resize wedge)")
            }
            .padding(.horizontal, 12)
            .padding(.top, -4)

            PhotoComandorColorWheel(
                selectedNode: activeNode,
                isInteractive: hasSelection,
                onUpdateWedge: { hue, satMin, satMax, hueSpan in
                    guard let idx = activeIndex else { return }
                    ranges[idx].baseHue = hue
                    ranges[idx].satMin = satMin
                    ranges[idx].satMax = satMax
                    ranges[idx].hueRange = hueSpan
                    notifyChange()
                }
            )
            .frame(width: 215, height: 215)
            .padding(.vertical, 2)

            HStack(spacing: 12) {
                Spacer()
                Button(action: pickColorFromScreen) {
                    Image(systemName: "eyedropper")
                        .font(.system(size: 13, weight: .medium))
                        .foregroundColor(Color(pcHex: 0xE68A1E).opacity(isPickingColor ? 1.0 : 0.9))
                }
                .buttonStyle(.plain)
                .help("Pick color from image")

                Button(action: resetSelectedNode) {
                    Image(systemName: "eyedropper.halffull")
                        .font(.system(size: 13))
                        .foregroundColor(.white.opacity(hasSelection ? 0.8 : 0.35))
                }
                .buttonStyle(.plain)
                .disabled(!hasSelection)
                .help("Reset selected color slice")
            }
            .padding(.horizontal, 14)

            PhotoComandorSliderRow(
                label: "Smoothness",
                value: binding(\.smoothness, default: 0),
                range: 0...100,
                isEnabled: hasSelection
            )

            sectionHeader("Amount")
            PhotoComandorSliderRow(
                label: "Hue",
                value: binding(\.hueShift, default: 0),
                range: -100...100,
                isEnabled: hasSelection,
                centered: true
            )
            PhotoComandorSliderRow(
                label: "Saturation",
                value: binding(\.saturation, default: 0),
                range: -100...100,
                isEnabled: hasSelection,
                centered: true
            )
            PhotoComandorSliderRow(
                label: "Lightness",
                value: binding(\.lightness, default: 0),
                range: -100...100,
                isEnabled: hasSelection,
                centered: true
            )

            if selectedTab != .basic {
                sectionHeader("Uniformity")
                PhotoComandorSliderRow(
                    label: "Hue",
                    value: binding(\.uniformityHue, default: 0),
                    range: 0...100,
                    isEnabled: hasSelection
                )
                PhotoComandorSliderRow(
                    label: "Saturation",
                    value: binding(\.uniformitySat, default: 0),
                    range: 0...100,
                    isEnabled: hasSelection
                )
                PhotoComandorSliderRow(
                    label: "Lightness",
                    value: binding(\.uniformityLight, default: 0),
                    range: 0...100,
                    isEnabled: hasSelection
                )
            }

            rangeTable
            bottomBar
        }
        .padding(.vertical, 10)
        .background(Color(pcHex: 0x262626))
        .foregroundColor(.white)
    }
}
