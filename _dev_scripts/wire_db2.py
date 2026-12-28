pv = "/Users/henrik/ApertureStudio/ApertureViews.swift"
sv = open(pv).read()

old_retouch = """                            HStack(spacing: 6) {
                                Button(action: { store.activeBrushTool = store.activeBrushTool == 1 ? 0 : 1 }) { Label(store.activeBrushTool == 1 ? "Spot Heal ON" : "Spot Heal", systemImage: "bandage") }.buttonStyle(.borderedProminent).controlSize(.small).tint(store.activeBrushTool == 1 ? .orange : .gray.opacity(0.35))
                                Button(action: { store.activeBrushTool = store.activeBrushTool == 2 ? 0 : 2 }) { Label(store.activeBrushTool == 2 ? "Brush ON" : "Brush", systemImage: "paintbrush") }.buttonStyle(.borderedProminent).controlSize(.small).tint(store.activeBrushTool == 2 ? .orange : .gray.opacity(0.35))
                            }
                            if store.activeBrushTool == 2 {
                                Picker("Effect", selection: $store.selectedBrushEffect) { ForEach(BrushEffect.allCases, id: \\.self) { e in Text(e.rawValue).tag(e) } }.labelsHidden().controlSize(.mini)
                            }
                            ApplePhotosGraySlider(title: "Brush Size", value: $store.brushRadius, range: 0.01...0.15, defaultValue: 0.04) {}"""

new_retouch = """                            HStack(spacing: 6) {
                                let isDodge = store.activeBrushTool == 2 && store.selectedBrushEffect == .dodge
                                let isBurn = store.activeBrushTool == 2 && store.selectedBrushEffect == .burn
                                Button(action: {
                                    if isDodge { store.activeBrushTool = 0 }
                                    else { store.selectedBrushEffect = .dodge; store.activeBrushTool = 2 }
                                }) {
                                    Label(isDodge ? "Dodge ON" : "Dodge (+)", systemImage: "sun.max.fill")
                                }
                                .buttonStyle(.borderedProminent).controlSize(.small).tint(isDodge ? .orange : .gray.opacity(0.35))

                                Button(action: {
                                    if isBurn { store.activeBrushTool = 0 }
                                    else { store.selectedBrushEffect = .burn; store.activeBrushTool = 2 }
                                }) {
                                    Label(isBurn ? "Burn ON" : "Burn (-)", systemImage: "moon.fill")
                                }
                                .buttonStyle(.borderedProminent).controlSize(.small).tint(isBurn ? .orange : .gray.opacity(0.35))
                            }
                            HStack(spacing: 6) {
                                Button(action: { store.activeBrushTool = store.activeBrushTool == 1 ? 0 : 1 }) { Label(store.activeBrushTool == 1 ? "Spot Heal ON" : "Spot Heal", systemImage: "bandage") }.buttonStyle(.borderedProminent).controlSize(.small).tint(store.activeBrushTool == 1 ? .orange : .gray.opacity(0.35))
                                Button(action: { store.activeBrushTool = store.activeBrushTool == 2 ? 0 : 2 }) { Label(store.activeBrushTool == 2 ? "Brush ON" : "Brush", systemImage: "paintbrush") }.buttonStyle(.borderedProminent).controlSize(.small).tint(store.activeBrushTool == 2 ? .orange : .gray.opacity(0.35))
                            }
                            if store.activeBrushTool == 2 {
                                Picker("Effect", selection: $store.selectedBrushEffect) { ForEach(BrushEffect.allCases, id: \\.self) { e in Text(e.rawValue).tag(e) } }.labelsHidden().controlSize(.mini)
                            }
                            HStack(spacing: 6) {
                                Button(action: { store.brushRadius = max(0.005, store.brushRadius - 0.01) }) {
                                    Label("Smaller ([)", systemImage: "minus.magnifyingglass").font(.caption2)
                                }
                                .buttonStyle(.bordered).controlSize(.mini)
                                Spacer()
                                Text("Size: \\(Int((store.brushRadius * 100).rounded()))%").font(.caption2.monospacedDigit()).foregroundColor(.secondary)
                                Spacer()
                                Button(action: { store.brushRadius = min(0.30, store.brushRadius + 0.01) }) {
                                    Label("Larger (])", systemImage: "plus.magnifyingglass").font(.caption2)
                                }
                                .buttonStyle(.bordered).controlSize(.mini)
                            }
                            ApplePhotosGraySlider(title: "Brush Size", value: $store.brushRadius, range: 0.005...0.30, defaultValue: 0.04) {}"""

assert old_retouch in sv
sv = sv.replace(old_retouch, new_retouch, 1)
open(pv, "w").write(sv)

pm = "/Users/henrik/ApertureStudio/ApertureMain.swift"
sm = open(pm).read()

old_overlay = """                            if store.activeBrushTool > 0 {
                                GeometryReader { geo in
                                    Color.clear.contentShape(Rectangle())
                                        .gesture(DragGesture(minimumDistance: 0)
                                            .onChanged { v in
                                                let nx = max(0, min(1, v.location.x / max(1, geo.size.width))), ny = max(0, min(1, v.location.y / max(1, geo.size.height)))
                                                if store.activeBrushTool == 2 { store.appendBrushPoint(CGPoint(x: nx, y: ny), isNewStroke: !isDraggingBrush); isDraggingBrush = true }
                                            }
                                            .onEnded { v in
                                                let nx = max(0, min(1, v.location.x / max(1, geo.size.width))), ny = max(0, min(1, v.location.y / max(1, geo.size.height)))
                                                if store.activeBrushTool == 1 { store.addSpotHeal(at: CGPoint(x: nx, y: ny)) }
                                                isDraggingBrush = false
                                            })
                                }
                            }"""

assert old_overlay in sm
sm = sm.replace(old_overlay, "                            if store.activeBrushTool > 0 {\n                                BrushCursorOverlay(store: store, isDraggingBrush: $isDraggingBrush)\n                            }", 1)

sm = sm.replace(
    "Button(action: { if store.selectedAsset != nil || isEditing { isEditing = true; inspectorTab = .adjustments; store.activeBrushTool = (store.activeBrushTool == 2 ? 0 : 2) } }) { Image(systemName: \"paintbrush\").foregroundColor(store.activeBrushTool == 2 ? .white : .primary).padding(4).background(store.activeBrushTool == 2 ? Color.orange : Color.clear, in: RoundedRectangle(cornerRadius: 5)) }.help(\"Adjustment Brush (B)\")",
    """Button(action: { if store.selectedAsset != nil || isEditing { isEditing = true; inspectorTab = .adjustments; if store.activeBrushTool == 2 && store.selectedBrushEffect == .dodge { store.activeBrushTool = 0 } else { store.selectedBrushEffect = .dodge; store.activeBrushTool = 2 } } }) { Image(systemName: "sun.max.fill").foregroundColor(store.activeBrushTool == 2 && store.selectedBrushEffect == .dodge ? .white : .primary).padding(4).background(store.activeBrushTool == 2 && store.selectedBrushEffect == .dodge ? Color.orange : Color.clear, in: RoundedRectangle(cornerRadius: 5)) }.help("Dodge Brush — Lighten")
                Button(action: { if store.selectedAsset != nil || isEditing { isEditing = true; inspectorTab = .adjustments; if store.activeBrushTool == 2 && store.selectedBrushEffect == .burn { store.activeBrushTool = 0 } else { store.selectedBrushEffect = .burn; store.activeBrushTool = 2 } } }) { Image(systemName: "moon.fill").foregroundColor(store.activeBrushTool == 2 && store.selectedBrushEffect == .burn ? .white : .primary).padding(4).background(store.activeBrushTool == 2 && store.selectedBrushEffect == .burn ? Color.orange : Color.clear, in: RoundedRectangle(cornerRadius: 5)) }.help("Burn Brush — Darken")
                Button(action: { if store.selectedAsset != nil || isEditing { isEditing = true; inspectorTab = .adjustments; store.activeBrushTool = (store.activeBrushTool == 2 ? 0 : 2) } }) { Image(systemName: "paintbrush").foregroundColor(store.activeBrushTool == 2 ? .white : .primary).padding(4).background(store.activeBrushTool == 2 ? Color.orange : Color.clear, in: RoundedRectangle(cornerRadius: 5)) }.help("Adjustment Brush (B)")"""
)

sm = sm.replace(
    "Button(\"Adjustment Brush\") { store.activeBrushTool = (store.activeBrushTool == 2 ? 0 : 2) }.keyboardShortcut(\"b\", modifiers: [])",
    """Button("Adjustment Brush") { store.activeBrushTool = (store.activeBrushTool == 2 ? 0 : 2) }.keyboardShortcut("b", modifiers: [])
                    Button("Decrease Brush Size") { store.brushRadius = max(0.005, store.brushRadius - 0.01) }.keyboardShortcut("[", modifiers: [])
                    Button("Increase Brush Size") { store.brushRadius = min(0.30, store.brushRadius + 0.01) }.keyboardShortcut("]", modifiers: [])"""
)

open(pm, "w").write(sm)
print("Dodge & Burn + pensel-cirkel bygget ind!")
