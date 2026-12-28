import SwiftUI

struct PhotoCommanderLayersPanel: View {
    @ObservedObject var store: LibraryStore
    @Binding var expandedPanels: Set<String>
    let soloMode: Bool

    private var isExpandedBinding: Binding<Bool> {
        Binding(
            get: { expandedPanels.contains("aimasks") },
            set: { open in
                if soloMode { expandedPanels = open ? ["aimasks"] : [] }
                else if open { expandedPanels.insert("aimasks") }
                else { expandedPanels.remove("aimasks") }
            }
        )
    }

    var body: some View {
        let masks = store.recipe.gc.adjustments
        let title = masks.isEmpty ? "Layers" : "Layers (\(masks.count))"
        ApplePhotosSection(
            title: title,
            systemImage: "square.3.layers.3d.top.filled",
            isActive: !masks.isEmpty,
            isExpanded: isExpandedBinding,
            onToggleExpand: {
                withAnimation(.easeInOut(duration: 0.16)) {
                    if soloMode { expandedPanels = expandedPanels.contains("aimasks") ? [] : ["aimasks"] }
                    else if expandedPanels.contains("aimasks") { expandedPanels.remove("aimasks") }
                    else { expandedPanels.insert("aimasks") }
                }
            },
            onReset: {
                store.selectedGcMaskID = nil
                store.showMaskOverlay = false
                store.gcObjectMaskOverlay = nil
                if store.activeBrushTool == 4 { store.activeBrushTool = 0 }
                store.recipe.gc.adjustments.removeAll()
                store.renderPreview()
            }
        ) {
            HStack(spacing: 4) {
                Button(action: { store.addFilledLayer() }) {
                    Label("Layer", systemImage: "plus")
                        .font(.system(size: 10.5, weight: .semibold))
                }
                .buttonStyle(.borderedProminent).tint(.orange).controlSize(.mini)

                Button("Subject") { store.addGcAIMask(kind: "subject", label: "Subject") }.controlSize(.mini).buttonStyle(.bordered).tint(.orange)
                Button("BG") { store.addGcAIMask(kind: "background", label: "Background") }.controlSize(.mini).buttonStyle(.bordered).tint(.orange)
                Button("Sky") { store.addGcAIMask(kind: "sky", label: "Sky") }.controlSize(.mini).buttonStyle(.bordered).tint(.orange)
                Button("Object") { store.addGcAIMask(kind: "object", label: "Object") }.controlSize(.mini).buttonStyle(.bordered).tint(.orange)
            }

            HStack(spacing: 4) {
                Menu("People & Face") {
                    Button("Whole Person") { store.addGcAIMask(kind: "part", label: "Person", phrase: "person", route: "whole") }
                    Button("Face") { store.addGcAIMask(kind: "part", label: "Face", phrase: "face", route: "whole") }
                    Button("Eyes") { store.addGcAIMask(kind: "part", label: "Eyes", phrase: "eyes", route: "whole") }
                    Button("Skin") { store.addGcAIMask(kind: "part", label: "Skin", phrase: "skin", route: "whole") }
                    Button("Hair") { store.addGcAIMask(kind: "part", label: "Hair", phrase: "hair", route: "whole") }
                }.controlSize(.mini)
                Menu("Landscape & Depth") {
                    Button("Water") { store.addGcAIMask(kind: "landscape", label: "Water", group: "water") }
                    Button("Foliage") { store.addGcAIMask(kind: "landscape", label: "Foliage", group: "foliage") }
                    Button("Mountain") { store.addGcAIMask(kind: "landscape", label: "Mountain", group: "mountain") }
                    Button("Depth Range") { store.addGcAIMask(kind: "depth", label: "Depth") }
                }.controlSize(.mini)
            }

            HStack(spacing: 6) {
                Button(action: { store.toggleRedMaskOverlay() }) {
                    Label(store.showMaskOverlay ? "Hide Red Mask" : "Show Red Mask (M)", systemImage: store.showMaskOverlay ? "eye.slash.fill" : "eye.fill")
                        .font(.system(size: 10.5, weight: .semibold))
                }
                .buttonStyle(.borderedProminent).tint(store.showMaskOverlay ? .red : .orange).controlSize(.mini)
                Spacer()
                if store.showMaskOverlay {
                    Text("RED MASK").font(.system(size: 9, weight: .bold)).foregroundColor(.red)
                }
            }

            ForEach(Array(masks.reversed()), id: \.id) { m in
                PhotoCommanderLayerRowView(store: store, layerID: m.id)
            }

            HStack(spacing: 6) {
                Image(systemName: "photo.fill").font(.system(size: 9.5))
                    .foregroundColor(store.selectedGcMaskID == nil ? .orange : .secondary)
                Text("Background (Base)").font(.system(size: 11, weight: .medium)).foregroundColor(.white.opacity(0.85))
                Spacer()
                Text("100%").font(.system(size: 9.5).monospacedDigit()).foregroundColor(.secondary)
            }
            .padding(.horizontal, 8).padding(.vertical, 5)
            .background(Color.white.opacity(store.selectedGcMaskID == nil ? 0.08 : 0.02), in: RoundedRectangle(cornerRadius: 6))
            .contentShape(Rectangle())
            .onTapGesture {
                store.selectedGcMaskID = nil
                if store.showMaskOverlay { store.hideRedMaskOverlay() }
                if store.activeBrushTool == 4 { store.activeBrushTool = 0 }
            }
        }
        .onAppear { store.refreshGcModelsStatus() }
    }
}

struct PhotoCommanderLayerRowView: View {
    @ObservedObject var store: LibraryStore
    let layerID: UInt64

    private func refreshMaskIfShown() {
        if store.showMaskOverlay { store.scheduleRedMaskRefresh() }
    }

    private func layerBinding<T>(_ keyPath: WritableKeyPath<RenderEdit.GcAdjustment, T>, default defaultValue: T) -> Binding<T> {
        Binding(
            get: {
                guard let idx = store.recipe.gc.adjustments.firstIndex(where: { $0.id == layerID }) else { return defaultValue }
                return store.recipe.gc.adjustments[idx][keyPath: keyPath]
            },
            set: { newVal in
                guard let idx = store.recipe.gc.adjustments.firstIndex(where: { $0.id == layerID }) else { return }
                store.recipe.gc.adjustments[idx][keyPath: keyPath] = newVal
            }
        )
    }

    var body: some View {
        if let idx = store.recipe.gc.adjustments.firstIndex(where: { $0.id == layerID }) {
            let m = store.recipe.gc.adjustments[idx]
            let totalCount = store.recipe.gc.adjustments.count
            let isSel = store.activeGcMaskID == layerID
            let showingRedMask = store.showMaskOverlay && isSel
            let shapeKind = m.mask.components.first?.shape.kind ?? "filled"

            VStack(alignment: .leading, spacing: 5) {
                HStack(spacing: 6) {
                    Button(action: {
                        store.selectedGcMaskID = layerID
                        if store.activeBrushTool == 4 && shapeKind != "object" && shapeKind != "sky" { store.activeBrushTool = 0 }
                        refreshMaskIfShown()
                    }) {
                        HStack(spacing: 5) {
                            Image(systemName: shapeKind == "filled" ? "square.fill" : "circle.lefthalf.filled")
                                .font(.system(size: 9.5))
                                .foregroundColor(isSel ? .orange : .secondary)
                            Text(m.name).font(.system(size: 11, weight: .semibold)).foregroundColor(.white).lineLimit(1)
                        }
                    }.buttonStyle(.plain)
                    Spacer()
                    if totalCount > 1 {
                        Button(action: { store.moveLayer(id: layerID, offset: 1) }) {
                            Image(systemName: "arrow.up").font(.system(size: 9)).foregroundColor(.secondary)
                        }.buttonStyle(.plain).disabled(idx == totalCount - 1)
                        Button(action: { store.moveLayer(id: layerID, offset: -1) }) {
                            Image(systemName: "arrow.down").font(.system(size: 9)).foregroundColor(.secondary)
                        }.buttonStyle(.plain).disabled(idx == 0)
                    }
                    Button(action: { store.duplicateLayer(id: layerID) }) {
                        Image(systemName: "plus.square.on.square").font(.system(size: 9.5)).foregroundColor(.secondary)
                    }.buttonStyle(.plain)
                    Button(action: {
                        if showingRedMask { store.hideRedMaskOverlay() }
                        else { store.selectedGcMaskID = layerID; store.showRedMaskOverlay() }
                    }) {
                        Image(systemName: showingRedMask ? "eye.fill" : "eye")
                            .font(.system(size: 10))
                            .foregroundColor(showingRedMask ? .red : .secondary)
                    }.buttonStyle(.plain).help("Show / hide this layer's red mask (M)")
                    Toggle("", isOn: layerBinding(\.enabled, default: true)).labelsHidden().controlSize(.mini)
                        .onChange(of: m.enabled) { _, _ in store.renderPreview(); refreshMaskIfShown() }
                    Button(action: {
                        let idToDelete = layerID
                        DispatchQueue.main.async {
                            if store.selectedGcMaskID == idToDelete {
                                store.selectedGcMaskID = nil; store.showMaskOverlay = false; store.gcObjectMaskOverlay = nil
                                if store.activeBrushTool == 4 { store.activeBrushTool = 0 }
                            }
                            store.recipe.gc.adjustments.removeAll { $0.id == idToDelete }
                            store.renderPreview()
                        }
                    }) { Image(systemName: "trash").font(.system(size: 10)).foregroundColor(.secondary) }.buttonStyle(.plain)
                }

                if isSel {
                    let reqModel: (id: String, title: String)? = {
                        switch shapeKind {
                        case "subject", "background": return ("birefnet-lite-2024-fp16-webgpu", "Subject & Background AI")
                        case "sky", "landscape": return ("eomt-s-coco-panoptic-640", "Sky & Landscape AI")
                        case "object": return ("sam2.1-hiera-small-fp32", "Object Selection (SAM 2.1)")
                        case "part": return ("sam3-fp16-top16-1", "People & Face AI (SAM 3)")
                        case "depth": return ("da3-metric-large-1", "Depth Range AI")
                        default: return nil
                        }
                    }()
                    if let rm = reqModel, store.gcModelStatus[rm.id] == false {
                        HStack(spacing: 6) {
                            Text("\(rm.title) missing").font(.system(size: 10)).foregroundColor(.orange)
                            Spacer()
                            if store.gcDownloadingModels.contains(rm.id) {
                                ProgressView().controlSize(.mini)
                            } else {
                                Button("Download Model") { store.downloadGcModel(rm.id, label: rm.title) }
                                    .controlSize(.mini).buttonStyle(.borderedProminent).tint(.orange)
                            }
                        }.padding(.vertical, 2)
                    }
                    HStack(spacing: 6) {
                        TextField("Layer Name", text: layerBinding(\.name, default: m.name))
                            .textFieldStyle(.roundedBorder).font(.system(size: 10)).frame(height: 20)
                        if shapeKind != "filled" {
                            Toggle("Invert", isOn: layerBinding(\.mask.invert, default: false)).font(.system(size: 10))
                                .onChange(of: m.mask.invert) { _, _ in store.renderPreview(); refreshMaskIfShown() }
                        }
                        if shapeKind == "object" || shapeKind == "sky" {
                            Button(store.activeBrushTool == 4 ? "Done Picking" : (shapeKind == "object" ? "Pick Object" : "Refine Sky")) {
                                store.selectedGcMaskID = layerID
                                store.activeBrushTool = (store.activeBrushTool == 4 ? 0 : 4)
                            }.controlSize(.mini).buttonStyle(.borderedProminent).tint(.orange)
                        }
                    }
                    ApplePhotosGraySlider(title: "Layer Opacity", value: layerBinding(\.opacity, default: 1.0), range: 0...1, defaultValue: 1.0, onInteractive: { store.renderPreview(isInteractive: true) }) { store.renderPreview(); refreshMaskIfShown() }
                    if shapeKind != "filled" {
                        ApplePhotosGraySlider(title: "Refine Edge", value: layerBinding(\.mask.refine, default: 0.0), range: 0...1, defaultValue: 0.0, onInteractive: { store.renderPreview(isInteractive: true) }) { store.renderPreview(); refreshMaskIfShown() }
                    }
                    ApplePhotosGraySlider(title: "Feather", value: layerBinding(\.mask.refine, default: 0.0), range: 0...1, defaultValue: 0, onInteractive: { store.renderPreview(isInteractive: true) }) { store.renderPreview(); refreshMaskIfShown() }
                    ApplePhotosGraySlider(title: "Exposure", value: layerBinding(\.look.light.exposure, default: 0.0), range: -4...4, defaultValue: 0, onInteractive: { store.renderPreview(isInteractive: true) }) { store.renderPreview(); refreshMaskIfShown() }
                    ApplePhotosGraySlider(title: "Contrast", value: layerBinding(\.look.light.tone.contrast, default: 1.0), range: 0.5...1.6, defaultValue: 1.0, onInteractive: { store.renderPreview(isInteractive: true) }) { store.renderPreview(); refreshMaskIfShown() }
                    ApplePhotosGraySlider(title: "Highlights", value: layerBinding(\.look.light.tone.highlights, default: 0.0), range: -2...2, defaultValue: 0, onInteractive: { store.renderPreview(isInteractive: true) }) { store.renderPreview(); refreshMaskIfShown() }
                    ApplePhotosGraySlider(title: "Shadows", value: layerBinding(\.look.light.tone.shadows, default: 0.0), range: -2...2, defaultValue: 0, onInteractive: { store.renderPreview(isInteractive: true) }) { store.renderPreview(); refreshMaskIfShown() }
                    ApplePhotosGraySlider(title: "Clarity", value: layerBinding(\.look.detail.clarity, default: 0.0), range: -1...1, defaultValue: 0, onInteractive: { store.renderPreview(isInteractive: true) }) { store.renderPreview(); refreshMaskIfShown() }
                    ApplePhotosGraySlider(title: "Dehaze", value: layerBinding(\.look.detail.dehaze, default: 0.0), range: -1...1, defaultValue: 0, onInteractive: { store.renderPreview(isInteractive: true) }) { store.renderPreview(); refreshMaskIfShown() }
                    ApplePhotosGraySlider(title: "Saturation", value: layerBinding(\.look.color.saturation, default: 0.0), range: -1...1, defaultValue: 0, onInteractive: { store.renderPreview(isInteractive: true) }) { store.renderPreview(); refreshMaskIfShown() }
                }
            }
            .padding(6)
            .background(Color.white.opacity(isSel ? 0.09 : 0.03), in: RoundedRectangle(cornerRadius: 6))
            .overlay(RoundedRectangle(cornerRadius: 6).stroke(isSel ? Color.orange.opacity(0.6) : Color.clear, lineWidth: 1))
        }
    }
}
