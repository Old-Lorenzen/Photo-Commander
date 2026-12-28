import SwiftUI
import AppKit

extension PhotoComandorColorEditorView {
    var tabBar: some View {
        HStack(spacing: 0) {
            ForEach(PhotoComandorColorTab.allCases) { tab in
                Button(action: {
                    selectedTab = tab
                    if tab == .basic && ranges.isEmpty {
                        loadBasicColorPresets()
                    }
                }) {
                    VStack(spacing: 5) {
                        Text(tab.rawValue)
                            .font(.system(size: 11.5, weight: selectedTab == tab ? .semibold : .regular))
                            .foregroundColor(selectedTab == tab ? Color(pcHex: 0xE68A1E) : .white.opacity(0.75))
                        Rectangle()
                            .fill(selectedTab == tab ? Color(pcHex: 0xE68A1E) : Color.clear)
                            .frame(height: 1.5)
                    }
                    .frame(maxWidth: .infinity)
                }
                .buttonStyle(.plain)
            }
        }
        .padding(.horizontal, 12)
        .overlay(
            Rectangle()
                .fill(Color.white.opacity(0.08))
                .frame(height: 1),
            alignment: .bottom
        )
    }

    func sectionHeader(_ title: String) -> some View {
        HStack {
            Text(title)
                .font(.system(size: 11, weight: .medium))
                .foregroundColor(.white.opacity(0.85))
                .padding(.leading, 82)
            Spacer()
        }
        .padding(.top, 2)
    }

    var rangeTable: some View {
        VStack(spacing: 0) {
            HStack(spacing: 0) {
                Spacer()
                Text("ΔH").frame(width: 44)
                Text("ΔS").frame(width: 44)
                Text("ΔL").frame(width: 44)
                Spacer().frame(width: 28)
            }
            .font(.system(size: 10.5, weight: .medium))
            .foregroundColor(.white.opacity(0.75))
            .padding(.vertical, 4)
            .background(Color(pcHex: 0x333333))

            ZStack {
                Color(pcHex: 0x1E1E1E)

                if !ranges.isEmpty {
                    ScrollView {
                        VStack(spacing: 1) {
                            ForEach($ranges) { $item in
                                HStack(spacing: 6) {
                                    Toggle("", isOn: $item.isEnabled)
                                        .toggleStyle(.checkbox)
                                        .labelsHidden()
                                        .onChange(of: item.isEnabled) { _ in notifyChange() }

                                    Circle()
                                        .fill(item.swatchColor)
                                        .frame(width: 10, height: 10)

                                    Text(item.name)
                                        .font(.system(size: 11))
                                        .lineLimit(1)

                                    Spacer()

                                    Text(String(format: "%.0f", item.hueShift))
                                        .frame(width: 40, alignment: .trailing)
                                    Text(String(format: "%.0f", item.saturation))
                                        .frame(width: 40, alignment: .trailing)
                                    Text(String(format: "%.0f", item.lightness))
                                        .frame(width: 40, alignment: .trailing)
                                }
                                .font(.system(size: 10.5, design: .monospaced))
                                .padding(.horizontal, 8)
                                .padding(.vertical, 4)
                                .background(selectedRangeID == item.id ? Color.white.opacity(0.12) : Color.clear)
                                .contentShape(Rectangle())
                                .onTapGesture {
                                    selectedRangeID = item.id
                                    if viewSelectedColorRange { notifyChange() }
                                }
                            }
                        }
                    }
                }
            }
            .frame(height: 82)
            .overlay(
                Rectangle()
                    .stroke(Color.white.opacity(0.08), lineWidth: 1)
            )
        }
        .padding(.horizontal, 8)
    }

    var bottomBar: some View {
        HStack(spacing: 8) {
            Toggle(isOn: $viewSelectedColorRange) {
                Text("View selected color range")
                    .font(.system(size: 11))
                    .foregroundColor(.white.opacity(hasSelection ? 0.85 : 0.45))
            }
            .toggleStyle(.checkbox)
            .disabled(!hasSelection)
            .onChange(of: viewSelectedColorRange) { _ in notifyChange() }

            Spacer()

            Button(action: invertSelectedRange) {
                HStack(spacing: 3) {
                    Image(systemName: "chart.pie.fill")
                        .font(.system(size: 11))
                    Text("Invert")
                        .font(.system(size: 10, weight: .medium))
                }
                .padding(.horizontal, 5)
                .padding(.vertical, 2)
                .background((activeNode?.isInverted ?? false) ? Color(pcHex: 0xE68A1E).opacity(0.22) : Color.clear)
                .cornerRadius(3)
                .foregroundColor((activeNode?.isInverted ?? false) ? Color(pcHex: 0xE68A1E) : .white.opacity(hasSelection ? 0.75 : 0.35))
            }
            .buttonStyle(.plain)
            .disabled(!hasSelection)
            .help("Invert selection (affect all colors except the picked color)")

            Button(action: addDefaultSampleRange) {
                Image(systemName: "plus")
                    .font(.system(size: 12, weight: .semibold))
                    .foregroundColor(.white.opacity(0.85))
            }
            .buttonStyle(.plain)
            .help("Add color range")

            Button(action: removeSelectedRange) {
                Image(systemName: "minus")
                    .font(.system(size: 12, weight: .semibold))
                    .foregroundColor(.white.opacity(hasSelection ? 0.85 : 0.35))
            }
            .buttonStyle(.plain)
            .disabled(!hasSelection)
            .help("Delete selected color range")
        }
        .padding(.horizontal, 10)
    }

    func notifyChange() {
        let mixer = PhotoComandorColorMixerOutput.compute(
            from: ranges,
            selectedNode: activeNode,
            isolateSelectedRange: viewSelectedColorRange
        )
        onEditChanged?(ranges, viewSelectedColorRange, mixer)
    }

    func pickColorFromScreen() {
        isPickingColor = true
        NSColorSampler().show { pickedColor in
            isPickingColor = false
            guard let rgb = pickedColor?.usingColorSpace(.sRGB) else { return }
            var h: CGFloat = 0, s: CGFloat = 0, b: CGFloat = 0, a: CGFloat = 0
            rgb.getHue(&h, saturation: &s, brightness: &b, alpha: &a)

            let newNode = PhotoComandorColorNode(
                name: selectedTab == .skinTone ? "Skin Tone (Protected)" : "Sample \(ranges.count + 1)",
                baseHue: Double(h) * 360.0,
                baseSaturation: Double(s),
                isInverted: false
            )
            ranges.append(newNode)
            selectedRangeID = newNode.id
            notifyChange()
        }
    }

    func addDefaultSampleRange() {
        let newNode = PhotoComandorColorNode(
            name: selectedTab == .skinTone ? "Skin Tone (Protected)" : "Color \(ranges.count + 1)",
            baseHue: selectedTab == .skinTone ? 24.0 : 210.0,
            baseSaturation: 0.65,
            isInverted: false
        )
        ranges.append(newNode)
        selectedRangeID = newNode.id
        notifyChange()
    }

    func removeSelectedRange() {
        guard let idx = activeIndex else { return }
        ranges.remove(at: idx)
        selectedRangeID = ranges.last?.id
        notifyChange()
    }

    func invertSelectedRange() {
        guard let idx = activeIndex else { return }
        ranges[idx].isInverted.toggle()
        notifyChange()
    }

    func resetSelectedNode() {
        guard let idx = activeIndex else { return }
        ranges[idx].hueShift = 0
        ranges[idx].saturation = 0
        ranges[idx].lightness = 0
        ranges[idx].uniformityHue = 0
        ranges[idx].uniformitySat = 0
        ranges[idx].uniformityLight = 0
        notifyChange()
    }

    func loadBasicColorPresets() {
        let presets: [(String, Double)] = [
            ("Red", 0), ("Orange", 30), ("Yellow", 58),
            ("Green", 120), ("Cyan", 185), ("Blue", 230), ("Magenta", 300)
        ]
        ranges = presets.map { PhotoComandorColorNode(name: $0.0, baseHue: $0.1, baseSaturation: 0.75, hueRange: 42) }
        selectedRangeID = ranges.first?.id
        notifyChange()
    }
}
