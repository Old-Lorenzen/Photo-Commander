import SwiftUI
import AppKit

struct PhotoCommanderToolbarModifier: ViewModifier {
    @ObservedObject var store: LibraryStore
    @Binding var searchQuery: String
    @Binding var targetParentFolderID: String?
    @Binding var newItemTitle: String
    @Binding var createSheetMode: Int
    @Binding var showLibraryDoctor: Bool
    @Binding var showLightTableSheet: Bool
    @Binding var showBookStudioSheet: Bool
    @Binding var showSlideshowStudioSheet: Bool
    @Binding var showWebJournalSheet: Bool
    @Binding var showExportPresetsSheet: Bool
    @Binding var isEditing: Bool
    @Binding var inspectorTab: InspectorTab
    @Binding var activeTab: Int
    @Binding var showRightInspector: Bool
    @Binding var showApertureLoupe: Bool
    @Binding var isLoupeZoom: Bool
    @Binding var showSpiritLevel: Bool
    @Binding var showFilmstrip: Bool
    @Binding var showKeywordManager: Bool
    @Binding var showProToolsSheet: Bool
    @Binding var showHUD: Bool
    @Binding var appearanceMode: Int
    @Binding var isFullScreen: Bool
    @Binding var splitCompare: Bool
    @Binding var showBefore: Bool
    let toggleFullScreen: () -> Void

    private func rotateHelp(_ dir: String) -> String {
        let n = store.isAllSelected ? store.filteredGridAssets.count : max(store.selectedAssetIDs.count, store.selectedAsset != nil ? 1 : 0)
        let key = dir == "left" ? "⌘R" : "⌥⌘R"
        return n > 1 ? "Rotér \(n) billeder mod \(dir == "left" ? "venstre" : "højre") (\(key))"
                     : "Rotér mod \(dir == "left" ? "venstre" : "højre") (\(key))"
    }

    func body(content: Content) -> some View {
        content
            .toolbar(id: "PhotoCommanderToolbar_v4") {
                ToolbarItem(id: "roter_venstre", placement: .navigation) {
                    Button(action: { store.rotate90CCW() }) {
                        Label("Rotér venstre", systemImage: "rotate.left")
                    }.disabled(store.selectedAsset == nil && store.selectedAssetIDs.isEmpty).help(rotateHelp("left"))
                }
                ToolbarItem(id: "roter_hoejre", placement: .navigation) {
                    Button(action: { store.rotate90CW() }) {
                        Label("Rotér højre", systemImage: "rotate.right")
                    }.disabled(store.selectedAsset == nil && store.selectedAssetIDs.isEmpty).help(rotateHelp("right"))
                }
                ToolbarItem(id: "beskaer_menu", placement: .navigation) {
                    Menu {
                        Button(action: { isEditing = true; activeTab = 0; showSpiritLevel.toggle() }) {
                            Label(showSpiritLevel ? "Skjul vaterpas" : "Ret ud (vaterpas)", systemImage: "level")
                        }
                        Divider()
                        Button("Fri beskæring") { store.applyAspectCrop(ratio: 0) }
                        Button("Kvadrat (1:1)") { store.applyAspectCrop(ratio: 1.0) }
                        Button("16:9 Widescreen") { store.applyAspectCrop(ratio: 16.0 / 9.0) }
                        Button("4:3 Standard") { store.applyAspectCrop(ratio: 4.0 / 3.0) }
                        Button("3:2 (35mm)") { store.applyAspectCrop(ratio: 3.0 / 2.0) }
                    } label: {
                        Label("Beskær", systemImage: "crop")
                            .foregroundColor(showSpiritLevel ? .orange : .primary)
                    }.disabled(store.selectedAsset == nil).help("Beskær, ret ud og aspektforhold")
                }
                ToolbarItem(id: "auto_forbedring", placement: .navigation) {
                    Button(action: { store.autoEnhance() }) {
                        Label("Auto", systemImage: "wand.and.stars")
                    }.disabled(store.selectedAsset == nil).help("Auto-forbedring (⌘U)")
                }
                ToolbarItem(id: "hvidbalance", placement: .navigation) {
                    Button(action: { store.isPickingWhiteBalance.toggle() }) {
                        Label("Hvidbalance", systemImage: "eyedropper.halffull")
                            .foregroundColor(store.isPickingWhiteBalance ? .orange : .primary)
                    }.disabled(store.selectedAsset == nil).help("Hvidbalance-pipette")
                }
                ToolbarItem(id: "ai_menu", placement: .navigation) {
                    Menu {
                        Button(action: { store.runRawForgeDenoise(model: "NAFNet") }) {
                            Label("AI-støjreduktion (NAFNet)", systemImage: "sparkles")
                        }
                        Button(action: { store.runRestoreAI() }) {
                            Label("AI-restaurering", systemImage: "wand.and.rays")
                        }
                        Button(action: { store.autoMLColorBalance() }) {
                            Label("ML Auto Color Balance", systemImage: "paintpalette")
                        }
                        Divider()
                        Button(action: { store.autoStackSimilarWithML() }) {
                            Label("ML Auto-stak ens billeder", systemImage: "square.stack.3d.up")
                        }
                        Divider()
                        Button(action: { NSApp.sendAction(Selector(("showSettingsWindow:")), to: nil, from: nil); DispatchQueue.main.asyncAfter(deadline: .now() + 0.1) { NotificationCenter.default.post(name: Notification.Name("OpenAIModelsSettings"), object: nil) } }) {
                            Label("AI Models...", systemImage: "cpu")
                        }
                    } label: {
                        Label("AI", systemImage: "sparkles")
                    }.disabled(store.selectedAsset == nil).help("AI-værktøjer")
                }
                ToolbarItem(id: "pletfjerning", placement: .navigation) {
                    Button(action: { store.activeBrushTool = (store.activeBrushTool == 1 ? 0 : 1) }) {
                        Label("Pletfjerning", systemImage: "bandage")
                            .foregroundColor(store.activeBrushTool == 1 ? .orange : .primary)
                    }.disabled(store.selectedAsset == nil).help("Pletfjerning (X)")
                }
                ToolbarItem(id: "pensler_menu", placement: .navigation) {
                    Menu {
                        Button(action: { store.selectedBrushEffect = .cleanUp; store.activeBrushTool = (store.activeBrushTool == 2 && store.selectedBrushEffect == .cleanUp ? 0 : 2) }) {
                            Label("Visk ud (AI-inpaint)", systemImage: "eraser")
                        }
                        Button(action: { store.selectedBrushEffect = .dodge; store.activeBrushTool = (store.activeBrushTool == 2 && store.selectedBrushEffect == .dodge ? 0 : 2) }) {
                            Label("Dodge (lys op)", systemImage: "paintbrush.pointed")
                        }
                        Button(action: { store.selectedBrushEffect = .burn; store.activeBrushTool = (store.activeBrushTool == 2 && store.selectedBrushEffect == .burn ? 0 : 2) }) {
                            Label("Burn (gør mørkere)", systemImage: "paintbrush")
                        }
                        Button(action: { store.selectedBrushEffect = .smooth; store.activeBrushTool = (store.activeBrushTool == 2 && store.selectedBrushEffect == .smooth ? 0 : 2) }) {
                            Label("Blødgør", systemImage: "drop")
                        }
                        Button(action: { store.selectedBrushEffect = .sharpen; store.activeBrushTool = (store.activeBrushTool == 2 && store.selectedBrushEffect == .sharpen ? 0 : 2) }) {
                            Label("Skarphed", systemImage: "triangle")
                        }
                        Button(action: { store.selectedBrushEffect = .saturate; store.activeBrushTool = (store.activeBrushTool == 2 && store.selectedBrushEffect == .saturate ? 0 : 2) }) {
                            Label("Mætning", systemImage: "circle.hexagongrid")
                        }
                        Divider()
                        Button("Større pensel (])") { store.brushRadius = min(0.25, store.brushRadius + 0.004) }
                        Button("Mindre pensel ([)") { store.brushRadius = max(0.004, store.brushRadius - 0.004) }
                        if store.activeBrushTool != 0 { Button("Afslut pensel") { store.activeBrushTool = 0 } }
                        Divider()
                        Button(action: { store.isPickingTargetColor.toggle() }) {
                            Label("Målrettet farve-pipette", systemImage: "eyedropper")
                        }
                        Button(action: {
                            if store.showMaskOverlay { store.showMaskOverlay = false }
                            else { if store.selectedMaskID == nil { store.selectedMaskID = store.recipe.aiMasks.first?.id }; store.showMaskOverlay = true }
                            store.renderPreview()
                        }) {
                            Label(store.showMaskOverlay ? "Skjul AI-masker (M)" : "Vis AI-masker (M)", systemImage: "eye")
                        }.disabled(store.recipe.aiMasks.isEmpty)
                    } label: {
                        Label("Pensler", systemImage: "paintbrush.pointed")
                            .foregroundColor((store.activeBrushTool == 2 || store.isPickingTargetColor || store.showMaskOverlay) ? .orange : .primary)
                    }.disabled(store.selectedAsset == nil).help("Pensler, visk ud og masker")
                }
                ToolbarItem(id: "bibliotek_menu", placement: .navigation) {
                    Menu {
                        Button(action: { store.importFilesFromPanel() }) { Label("Importer fotos (⇧⌘I)", systemImage: "square.and.arrow.down") }
                        Divider()
                        Button("Nyt album") { targetParentFolderID = store.isFolderID(store.selectedAlbumID) ? store.selectedAlbumID : nil; newItemTitle = ""; createSheetMode = 2 }
                        Button("Ny mappe") { targetParentFolderID = store.isFolderID(store.selectedAlbumID) ? store.selectedAlbumID : nil; newItemTitle = ""; createSheetMode = 1 }
                        Button("Nyt smart-album...") { newItemTitle = ""; createSheetMode = 3 }
                        Divider()
                        Button(action: { showKeywordManager.toggle() }) { Label("Nøgleord", systemImage: "tag") }
                        Button(action: { showLibraryDoctor = true }) { Label("Bibliotekstjek...", systemImage: "stethoscope") }
                    } label: {
                        Label("Opret", systemImage: "plus")
                    }
                }
                ToolbarItem(id: "visning_tab", placement: .principal) {
                    Picker("Visning", selection: $activeTab) {
                        Image(systemName: "square.grid.2x2").tag(0)
                        Image(systemName: "map").tag(1)
                    }.pickerStyle(.segmented).frame(width: 68)
                }
                ToolbarItem(id: "visning_menu", placement: .primaryAction) {
                    Menu {
                        Button(splitCompare ? "Split View ✓" : "Split View") { splitCompare.toggle(); if splitCompare { showBefore = false } }
                        Button(showBefore ? "Før/Efter ✓" : "Før/Efter") { showBefore.toggle(); if showBefore { splitCompare = false } }
                        Button(showApertureLoupe ? "Lupe ✓" : "Lupe (Z)") { showApertureLoupe.toggle() }
                        Button(isLoupeZoom ? "100% Zoom ✓" : "100% Zoom") { isLoupeZoom.toggle() }
                        Divider()
                        Button(showFilmstrip ? "Skjul filmstrip" : "Vis filmstrip") { showFilmstrip.toggle() }
                        Button(showHUD ? "Skjul EXIF HUD" : "Vis EXIF HUD") { showHUD.toggle() }
                        Button(isFullScreen ? "Afslut fuld skærm" : "Fuld skærm") { toggleFullScreen() }
                        Divider()
                        Picker("Sorter efter", selection: $store.sortCriterion) {
                            Text("Optagelsesdato").tag(0); Text("Tilføjet dato").tag(1); Text("Filnavn").tag(2)
                        }
                        Button(store.sortAscending ? "Stigende" : "Faldende") { store.sortAscending.toggle(); store.loadAssets() }
                    } label: { Label("Visning", systemImage: "eye") }.onChange(of: store.sortCriterion) { store.loadAssets() }
                }
                ToolbarItem(id: "lift_stamp", placement: .primaryAction) {
                    Menu {
                        Button("Kopiér justeringer (⇧⌘C)") { if let a = store.selectedAsset { store.liftFromAsset(a) } }.disabled(store.selectedAsset == nil)
                        Button("Indsæt justeringer (⇧⌘V)") { store.stampToSelectedAssets() }.disabled(store.liftedRecipe == nil)
                    } label: { Label("Kopiér/Indsæt", systemImage: "doc.on.clipboard") }
                }
                ToolbarItem(id: "projekter", placement: .primaryAction) {
                    Menu {
                        Button("Light Table") { showLightTableSheet = true }
                        Button("Fotobog") { showBookStudioSheet = true }
                        Button("Lysbilledshow") { showSlideshowStudioSheet = true }
                        Button("Webgalleri") { showWebJournalSheet = true }
                        Divider()
                        Button("Pro Tools...") { showProToolsSheet = true }.disabled(store.selectedAsset == nil)
                        Button("Eksportforudindstillinger...") { showExportPresetsSheet = true }
                        Button(appearanceMode == 2 ? "Skift til mørkt tema" : "Skift til lyst tema") { appearanceMode = (appearanceMode == 2 ? 1 : 2) }
                    } label: { Label("Projekter", systemImage: "sparkles.rectangle.stack") }
                }
                ToolbarItem(id: "del", placement: .primaryAction) {
                    Button(action: { store.shareSelectedAssets() }) { Label("Del", systemImage: "square.and.arrow.up") }.disabled(store.selectedAsset == nil && store.selectedAssetIDs.isEmpty)
                }
                ToolbarItem(id: "eksporter", placement: .primaryAction) {
                    Button(action: { store.showExportDialog() }) { Label("Eksporter", systemImage: "square.and.arrow.up.on.square") }.disabled(store.selectedAsset == nil && store.selectedAssetIDs.isEmpty)
                }
                ToolbarItem(id: "sidepanel", placement: .primaryAction) {
                    Button(action: { NotificationCenter.default.post(name: NSNotification.Name("ToggleInspectorPanel"), object: nil); withAnimation(.easeInOut(duration: 0.16)) { showRightInspector.toggle() } }) { Label("Inspector", systemImage: "sidebar.right") }
                }
            }
            .searchable(text: $searchQuery, placement: .toolbar, prompt: "Søg fotos...")
            .toolbarRole(.editor)
    }
}
