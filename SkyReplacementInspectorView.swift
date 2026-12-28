import SwiftUI
import UniformTypeIdentifiers

struct SkyReplacementInspectorView: View {
    @ObservedObject var store: LibraryStore
    @ObservedObject var dt = DarktableEmbeddedEngine.shared

    private var sky: SkyReplacementSettings {
        get { store.recipe.skyReplacement }
        nonmutating set { store.recipe.skyReplacement = newValue }
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            LazyVGrid(columns: [GridItem(.flexible()), GridItem(.flexible())], spacing: 5) {
                ForEach(SkyPresetKind.allCases.filter { $0 != .none && $0 != .customImage }) { preset in
                    let isSelected = sky.enabled && sky.preset == preset
                    let sw = preset.swatchColors
                    Button {
                        var s = store.recipe.skyReplacement
                        s.enabled = true
                        s.preset = preset
                        store.recipe.skyReplacement = s
                        dt.enabledModules.insert("sky_replacement")
                        store.renderPreview(isInteractive: false)
                    } label: {
                        HStack(spacing: 6) {
                            LinearGradient(
                                colors: [
                                    Color(red: sw.top.0, green: sw.top.1, blue: sw.top.2),
                                    Color(red: sw.bottom.0, green: sw.bottom.1, blue: sw.bottom.2)
                                ],
                                startPoint: .top,
                                endPoint: .bottom
                            )
                            .frame(width: 18, height: 18)
                            .clipShape(RoundedRectangle(cornerRadius: 4))
                            .overlay(RoundedRectangle(cornerRadius: 4).stroke(Color.white.opacity(0.25), lineWidth: 0.7))

                            Text(preset.displayName)
                                .font(.system(size: 10, weight: isSelected ? .bold : .medium))
                                .lineLimit(1)
                            Spacer(minLength: 0)
                        }
                        .padding(.horizontal, 6)
                        .padding(.vertical, 4)
                        .background(isSelected ? Color.orange.opacity(0.22) : Color.white.opacity(0.05), in: RoundedRectangle(cornerRadius: 6))
                        .overlay(RoundedRectangle(cornerRadius: 6).stroke(isSelected ? Color.orange : Color.clear, lineWidth: 1))
                    }
                    .buttonStyle(.plain)
                }
            }

            HStack(spacing: 6) {
                Button {
                    let panel = NSOpenPanel()
                    panel.title = "Choose Custom Sky Photo"
                    panel.allowedContentTypes = [.image]
                    panel.allowsMultipleSelection = false
                    if panel.runModal() == .OK, let url = panel.url {
                        var s = store.recipe.skyReplacement
                        s.enabled = true
                        s.preset = .customImage
                        s.customSkyPath = url.path
                        store.recipe.skyReplacement = s
                        dt.enabledModules.insert("sky_replacement")
                        store.renderPreview(isInteractive: false)
                    }
                } label: {
                    Label("Custom Sky Photo…", systemImage: "photo.badge.plus")
                        .font(.system(size: 10.5, weight: .medium))
                }
                .buttonStyle(.bordered)
                .controlSize(.mini)

                Spacer()

                if sky.enabled {
                    Toggle("Flip", isOn: Binding(
                        get: { store.recipe.skyReplacement.flipHorizontal },
                        set: { store.recipe.skyReplacement.flipHorizontal = $0; store.renderPreview(isInteractive: false) }
                    ))
                    .toggleStyle(.button)
                    .controlSize(.mini)
                    .tint(.orange)

                    Button("Reset") {
                        store.recipe.skyReplacement = SkyReplacementSettings()
                        dt.enabledModules.remove("sky_replacement")
                        store.renderPreview(isInteractive: false)
                    }
                    .controlSize(.mini)
                    .foregroundColor(.red)
                }
            }

            if sky.enabled {
                Divider()
                skySlider("Horizon Shift", value: Binding(
                    get: { store.recipe.skyReplacement.horizonShift },
                    set: { store.recipe.skyReplacement.horizonShift = $0; store.renderPreview(isInteractive: true) }
                ), range: -0.35...0.35, fmt: "%+.2f")

                skySlider("Edge Feather", value: Binding(
                    get: { store.recipe.skyReplacement.edgeFeather },
                    set: { store.recipe.skyReplacement.edgeFeather = $0; store.renderPreview(isInteractive: true) }
                ), range: 0.0...1.0, pct: true)

                skySlider("Sky Brightness", value: Binding(
                    get: { store.recipe.skyReplacement.skyBrightness },
                    set: { store.recipe.skyReplacement.skyBrightness = $0; store.renderPreview(isInteractive: true) }
                ), range: -2.0...2.0, fmt: "%+.2f EV")

                skySlider("Sky Warmth", value: Binding(
                    get: { store.recipe.skyReplacement.skyWarmth },
                    set: { store.recipe.skyReplacement.skyWarmth = $0; store.renderPreview(isInteractive: true) }
                ), range: -2500...2500, fmt: "%+.0fK")

                skySlider("Atmosphere Haze", value: Binding(
                    get: { store.recipe.skyReplacement.atmosphereBlend },
                    set: { store.recipe.skyReplacement.atmosphereBlend = $0; store.renderPreview(isInteractive: true) }
                ), range: 0.0...1.0, pct: true)

                skySlider("Foreground Relight", value: Binding(
                    get: { store.recipe.skyReplacement.foregroundRelight },
                    set: { store.recipe.skyReplacement.foregroundRelight = $0; store.renderPreview(isInteractive: true) }
                ), range: 0.0...1.0, pct: true)
            }
        }
    }

    private func skySlider(_ label: String, value: Binding<Double>, range: ClosedRange<Double>, fmt: String = "%.2f", pct: Bool = false) -> some View {
        HStack(spacing: 6) {
            Text(label).font(.caption2).foregroundColor(.secondary).frame(width: 92, alignment: .leading).lineLimit(1)
            Slider(value: value, in: range) { editing in
                if !editing {
                    store.isDraggingAdjustment = false
                    store.renderPreview(isInteractive: false)
                } else {
                    store.isDraggingAdjustment = true
                }
            }
            .controlSize(.mini)
            .tint(.orange)
            let disp = pct ? "\(Int((value.wrappedValue * 100).rounded()))%" : String(format: fmt, value.wrappedValue)
            Text(disp).font(.caption2.monospacedDigit()).foregroundColor(.secondary).frame(width: 46, alignment: .trailing)
        }
    }
}
