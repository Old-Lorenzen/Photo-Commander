import SwiftUI

struct StudioEVHistogramView: View {
    @ObservedObject var store: LibraryStore
    @ObservedObject private var analyzer = DarktableScopeAnalyzer.shared

    @State private var scopeMode: DarktableScopeMode = .histogram
    @State private var isLogScale: Bool = true
    @State private var showR: Bool = true
    @State private var showG: Bool = true
    @State private var showB: Bool = true
    @State private var dragZoneLabel: String?
    @State private var dragStartValue: Double?

    var body: some View {
        VStack(spacing: 4) {
            // Top Darktable Scope Toolbar: Clipping + Mode + Log/Lin + R/G/B
            HStack(spacing: 5) {
                Button(action: { store.showShadowClipping.toggle(); store.renderPreview() }) {
                    Image(systemName: "triangle.fill")
                        .font(.system(size: 7))
                        .foregroundColor(store.showShadowClipping ? .cyan : .secondary)
                }
                .buttonStyle(.plain)
                .help("Shadow Clipping Indicator")

                // Cycle or pick scope mode (Hist / Wave / Parade / Vector)
                HStack(spacing: 2) {
                    ForEach(DarktableScopeMode.allCases) { m in
                        Button(action: { scopeMode = m }) {
                            Text(m.rawValue)
                                .font(.system(size: 8.5, weight: scopeMode == m ? .bold : .medium))
                                .foregroundColor(scopeMode == m ? .orange : .white.opacity(0.55))
                                .padding(.horizontal, 4)
                                .padding(.vertical, 1.5)
                                .background(scopeMode == m ? Color.orange.opacity(0.18) : Color.clear, in: RoundedRectangle(cornerRadius: 3))
                        }
                        .buttonStyle(.plain)
                    }
                }

                Spacer(minLength: 0)

                // Log / Linear scale toggle
                Button(action: { isLogScale.toggle() }) {
                    Text(isLogScale ? "LOG" : "LIN")
                        .font(.system(size: 8, weight: .bold, design: .monospaced))
                        .foregroundColor(isLogScale ? .orange : .white.opacity(0.55))
                }
                .buttonStyle(.plain)
                .help("Toggle Logarithmic / Linear Scale")

                // R / G / B Channel Toggles
                channelToggle("R", active: $showR, color: Color(red: 1.0, green: 0.30, blue: 0.30))
                channelToggle("G", active: $showG, color: Color(red: 0.28, green: 0.90, blue: 0.42))
                channelToggle("B", active: $showB, color: Color(red: 0.32, green: 0.62, blue: 1.0))

                Button(action: { store.showHighlightClipping.toggle(); store.renderPreview() }) {
                    Image(systemName: "triangle.fill")
                        .font(.system(size: 7))
                        .foregroundColor(store.showHighlightClipping ? .red : .secondary)
                }
                .buttonStyle(.plain)
                .help("Highlight Clipping Indicator")
            }
            .frame(maxWidth: .infinity)
            .padding(.horizontal, 2)

            // Scope Canvas with Darktable Interactive Exposure / Black-Point Drag
            GeometryReader { geo in
                let w = geo.size.width
                ZStack(alignment: .topTrailing) {
                    RoundedRectangle(cornerRadius: 5, style: .continuous)
                        .fill(Color(white: 0.10))

                    PhotoComandorDarktableScopeCanvas(
                        analyzer: analyzer,
                        mode: scopeMode,
                        isLogScale: isLogScale,
                        showR: showR,
                        showG: showG,
                        showB: showB
                    )

                    if let label = dragZoneLabel {
                        Text(label)
                            .font(.system(size: 9.5, weight: .bold, design: .monospaced))
                            .foregroundColor(.orange)
                            .padding(.horizontal, 6)
                            .padding(.vertical, 2)
                            .background(Color.black.opacity(0.75), in: Capsule())
                            .padding(4)
                    }
                }
                .contentShape(Rectangle())
                .gesture(
                    DragGesture(minimumDistance: 2)
                        .onChanged { g in
                            let isBlacksZone = g.startLocation.x < w * 0.25
                            let deltaRatio = Double((g.location.x - g.startLocation.x) / max(1, w))
                            if isBlacksZone {
                                if dragStartValue == nil { dragStartValue = store.recipe.gc.light.tone.blacks }
                                let next = min(0.3, max(-0.3, (dragStartValue ?? 0) + deltaRatio * 0.4))
                                store.recipe.gc.light.tone.blacks = next
                                dragZoneLabel = String(format: "Blacks %+.2f", next)
                            } else {
                                if dragStartValue == nil { dragStartValue = store.recipe.gc.light.exposure }
                                let next = min(4.0, max(-4.0, (dragStartValue ?? 0) + deltaRatio * 3.0))
                                store.recipe.gc.light.exposure = next
                                dragZoneLabel = String(format: "Exposure %+.2f EV", next)
                            }
                            store.renderPreview(isInteractive: true)
                        }
                        .onEnded { _ in
                            dragStartValue = nil
                            dragZoneLabel = nil
                            store.renderPreview()
                        }
                )
            }
            .onAppear { store.histogramPanelVisible = true; store.requestHistogramRefresh() }
            .onDisappear { store.histogramPanelVisible = false }
            .frame(height: 68)
            .clipShape(RoundedRectangle(cornerRadius: 5, style: .continuous))
            .overlay(RoundedRectangle(cornerRadius: 5, style: .continuous).stroke(Color.white.opacity(0.14), lineWidth: 1))

            HStack {
                Text("Blacks").frame(maxWidth: .infinity)
                Text("-1 EV").frame(maxWidth: .infinity)
                Text("0 EV").frame(maxWidth: .infinity).foregroundColor(.white.opacity(0.75))
                Text("+1 EV").frame(maxWidth: .infinity)
                Text("+2 EV").frame(maxWidth: .infinity)
            }
            .font(.system(size: 8.5, weight: .medium, design: .monospaced))
            .foregroundColor(.white.opacity(0.45))
        }
    }

    private func channelToggle(_ title: String, active: Binding<Bool>, color: Color) -> some View {
        Button(action: { active.wrappedValue.toggle() }) {
            Text(title)
                .font(.system(size: 8, weight: .bold, design: .monospaced))
                .foregroundColor(active.wrappedValue ? color : .white.opacity(0.3))
        }
        .buttonStyle(.plain)
    }
}
