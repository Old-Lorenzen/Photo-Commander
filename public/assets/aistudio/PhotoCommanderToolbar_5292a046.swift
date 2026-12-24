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

    private var isPointerActive: Bool {
        store.activeBrushTool == 0 && !store.isPickingWhiteBalance && !showApertureLoupe && !isLoupeZoom && !showSpiritLevel
    }

    func body(content: Content) -> some View {
        content
            // A fixed (non-customizable) toolbar. The old `.toolbar(id:)` variant is user-editable,
            // and macOS persisted an empty item list, so the whole toolbar went blank and new items
            // never appeared. Fixed items always render and update with the build.
            .toolbar(id: "PhotoCommanderToolbar_v3") {
                // Rotate: for the grid, for one photo or for the whole selection.
                ToolbarItem(id: "roter_venstre", placement: .navigation) {
                    Button(action: { store.rotate90CCW() }) {
                        Label("Roter venstre", systemImage: "rotate.left")
                    }.disabled(store.selectedAsset == nil && store.selectedAssetIDs.isEmpty)
                        .help(rotateHelp("left"))
                }
                ToolbarItem(id: "roter_h_jre", placement: .navigation) {
                    Button(action: { store.rotate90CW() }) {
                        Label("Roter højre", systemImage: "rotate.right")
                    }.disabled(store.selectedAsset == nil && store.selectedAssetIDs.isEmpty)
                        .help(rotateHelp("right"))
                }
                ToolbarItem(id: "auto_forbedring", placement: .navigation) {
                    Button(action: { store.autoEnhance(); store.renderPreviewThenFinal() }) {
                        Label("Auto-forbedring", systemImage: "wand.and.stars")
                    }.disabled(store.selectedAsset == nil).help("Auto-forbedring (⌘U)")
                }
                ToolbarItem(id: "rediger", placement: .navigation) {
                    Button(action: { if let a = store.selectedAsset { store.selectOnly(a); isEditing = true; showRightInspector = true } }) {
                        Label("Rediger", systemImage: "slider.horizontal.3")
                    }.disabled(store.selectedAsset == nil).help("Rediger foto")
                }
                ToolbarItem(id: "hvidbalance", placement: .navigation) {
                    Button(action: { store.isPickingWhiteBalance.toggle() }) {
                        Label("Hvidbalance", systemImage: "eyedropper.halffull")
                            .foregroundColor(store.isPickingWhiteBalance ? .accentColor : .primary)
                    }.disabled(store.selectedAsset == nil).help("Hvidbalance-pipette")
                }
                ToolbarItem(id: "pletfjerning", placement: .navigation) {
                    Button(action: { store.activeBrushTool = (store.activeBrushTool == 1 ? 0 : 1) }) {
                        Label("Pletfjerning", systemImage: "bandage")
                            .foregroundColor(store.activeBrushTool == 1 ? .accentColor : .primary)
                    }.disabled(store.selectedAsset == nil).help("Pletfjerning (X)")
                }
                ToolbarItem(id: "maske_overlay", placement: .navigation) {
                    Button(action: { if store.showMaskOverlay { store.showMaskOverlay = false } else { if store.selectedMaskID == nil { store.selectedMaskID = store.recipe.aiMasks.first?.id }; store.showMaskOverlay = true }; store.renderPreview() }) {
                        Label("Maske-overlay", systemImage: store.showMaskOverlay ? "eye.fill" : "eye")
                            .foregroundColor(store.showMaskOverlay ? .orange : .primary)
                    }.disabled(store.recipe.aiMasks.isEmpty).help("Vis/skjul AI-maskeoverlay (M)")
                }
                // ---- Auto / quick fixes ----
                ToolbarItem(id: "ai_st_jreduktion", placement: .navigation) {
                    Button(action: { store.runRawForgeDenoise(model: "NAFNet") }) {
                        Label("AI-støjreduktion", systemImage: "sparkles")
                    }.disabled(store.selectedAsset == nil).help("AI-støjreduktion (Natural)")
                }
                ToolbarItem(id: "ai_restaurering", placement: .navigation) {
                    Button(action: { store.runRestoreAI() }) {
                        Label("AI-restaurering", systemImage: "wand.and.rays")
                    }.disabled(store.selectedAsset == nil).help("AI-restaurering af gamle/skadede fotos")
                }
                // ---- Panel, crop, loupe ----
                ToolbarItem(id: "panelvisning", placement: .navigation) {
                    Button(action: { showFilmstrip.toggle() }) {
                        Label("Panelvisning", systemImage: "rectangle.split.1x2")
                            .foregroundColor(showFilmstrip ? .accentColor : .primary)
                    }.help("Vis/skjul filmstrip")
                }
                ToolbarItem(id: "besk_r_ret_ud", placement: .navigation) {
                    Button(action: { isEditing = true; activeTab = 0; showSpiritLevel.toggle() }) {
                        Label("Beskær & Ret ud", systemImage: "crop")
                            .foregroundColor(showSpiritLevel ? .accentColor : .primary)
                    }.disabled(store.selectedAsset == nil).help("Beskær og ret ud (vandret-linje)")
                }
                ToolbarItem(id: "lupe", placement: .navigation) {
                    Button(action: { showApertureLoupe.toggle() }) {
                        Label("Lupe", systemImage: "magnifyingglass")
                            .foregroundColor(showApertureLoupe ? .accentColor : .primary)
                    }.disabled(store.selectedAsset == nil).help("Forstørrelseslupe (Z)")
                }
                // ---- Local adjustments: dodge, burn, target colour, levels ----
                ToolbarItem(id: "dodge", placement: .navigation) {
                    Button(action: { store.selectedBrushEffect = .dodge; store.activeBrushTool = (store.activeBrushTool == 2 && store.selectedBrushEffect == .dodge ? 0 : 2) }) {
                        Label("Dodge", systemImage: "paintbrush.pointed")
                            .foregroundColor(store.activeBrushTool == 2 && store.selectedBrushEffect == .dodge ? .accentColor : .primary)
                    }.disabled(store.selectedAsset == nil).help("Lys op med pensel (dodge)")
                }
                ToolbarItem(id: "burn", placement: .navigation) {
                    Button(action: { store.selectedBrushEffect = .burn; store.activeBrushTool = (store.activeBrushTool == 2 && store.selectedBrushEffect == .burn ? 0 : 2) }) {
                        Label("Burn", systemImage: "paintbrush")
                            .foregroundColor(store.activeBrushTool == 2 && store.selectedBrushEffect == .burn ? .accentColor : .primary)
                    }.disabled(store.selectedAsset == nil).help("Gør mørkere med pensel (burn)")
                }
                ToolbarItem(id: "farvev_lger", placement: .navigation) {
                    Button(action: { store.isPickingTargetColor.toggle() }) {
                        Label("Farvevælger", systemImage: "eyedropper")
                            .foregroundColor(store.isPickingTargetColor ? .accentColor : .primary)
                    }.disabled(store.selectedAsset == nil).help("Målrettet farve-pipette")
                }
                ToolbarItem(id: "niveauer_kurver", placement: .navigation) {
                    Button(action: { isEditing = true; showRightInspector = true; inspectorTab = .adjustments }) {
                        Label("Niveauer & kurver", systemImage: "circle.lefthalf.filled")
                    }.disabled(store.selectedAsset == nil).help("Niveauer, kurver og lysstyrke")
                }
                // ---- Light: exposure and shadows ----
                ToolbarItem(id: "eksponering", placement: .navigation) {
                    Button(action: { isEditing = true; showRightInspector = true; inspectorTab = .adjustments }) {
                        Label("Eksponering", systemImage: "sun.max")
                    }.disabled(store.selectedAsset == nil).help("Eksponering og lysstyrke")
                }
                ToolbarItem(id: "skygger_h_jlys", placement: .navigation) {
                    Button(action: { isEditing = true; showRightInspector = true; inspectorTab = .adjustments }) {
                        Label("Skygger & højlys", systemImage: "moon")
                    }.disabled(store.selectedAsset == nil).help("Skygger, højlys og kontrast")
                }
                // ---- Detail: straighten, brushes, masks ----
                ToolbarItem(id: "v_rkt_j", placement: .navigation) {
                    Button(action: { isEditing = true; showRightInspector = true; inspectorTab = .adjustments }) {
                        Label("Værktøj", systemImage: "pencil.tip")
                    }.disabled(store.selectedAsset == nil).help("Justeringer")
                }
                ToolbarItem(id: "visk_ud", placement: .navigation) {
                    Button(action: { store.selectedBrushEffect = .cleanUp; store.activeBrushTool = (store.activeBrushTool == 2 && store.selectedBrushEffect == .cleanUp ? 0 : 2) }) {
                        Label("Visk ud", systemImage: "eraser")
                            .foregroundColor(store.activeBrushTool == 2 && store.selectedBrushEffect == .cleanUp ? .accentColor : .primary)
                    }.disabled(store.selectedAsset == nil).help("Visk ud (AI-inpaint pensel)")
                }
                ToolbarItem(id: "mindre_pensel", placement: .navigation) {
                    Button(action: { store.brushRadius = max(0.004, store.brushRadius - 0.004) }) {
                        Label("Mindre pensel", systemImage: "circle.dashed")
                    }.disabled(store.activeBrushTool == 0).help("Mindre pensel ([)")
                }
                ToolbarItem(id: "st_rre_pensel", placement: .navigation) {
                    Button(action: { store.brushRadius = min(0.25, store.brushRadius + 0.004) }) {
                        Label("Større pensel", systemImage: "circle.dashed.inset.filled")
                    }.disabled(store.activeBrushTool == 0).help("Større pensel (])")
                }
                ToolbarItem(id: "bl_dg_r", placement: .navigation) {
                    Button(action: { store.selectedBrushEffect = .smooth; store.activeBrushTool = (store.activeBrushTool == 2 && store.selectedBrushEffect == .smooth ? 0 : 2) }) {
                        Label("Blødgør", systemImage: "rectangle.dashed")
                            .foregroundColor(store.activeBrushTool == 2 && store.selectedBrushEffect == .smooth ? .accentColor : .primary)
                    }.disabled(store.selectedAsset == nil).help("Blødgør (smooth-pensel)")
                }
                ToolbarItem(id: "skarphed", placement: .navigation) {
                    Button(action: { store.selectedBrushEffect = .sharpen; store.activeBrushTool = (store.activeBrushTool == 2 && store.selectedBrushEffect == .sharpen ? 0 : 2) }) {
                        Label("Skarphed", systemImage: "square.dashed")
                            .foregroundColor(store.activeBrushTool == 2 && store.selectedBrushEffect == .sharpen ? .accentColor : .primary)
                    }.disabled(store.selectedAsset == nil).help("Lokal skarphed")
                }
                ToolbarItem(id: "m_tning", placement: .navigation) {
                    Button(action: { store.selectedBrushEffect = .saturate; store.activeBrushTool = (store.activeBrushTool == 2 && store.selectedBrushEffect == .saturate ? 0 : 2) }) {
                        Label("Mætning", systemImage: "square.dashed.inset.filled")
                            .foregroundColor(store.activeBrushTool == 2 && store.selectedBrushEffect == .saturate ? .accentColor : .primary)
                    }.disabled(store.selectedAsset == nil).help("Lokal mætning")
                }
                ToolbarItem(id: "masker", placement: .navigation) {
                    Button(action: { if store.showMaskOverlay { store.showMaskOverlay = false } else { if store.selectedMaskID == nil { store.selectedMaskID = store.recipe.aiMasks.first?.id }; store.showMaskOverlay = true }; store.renderPreview() }) {
                        Label("Masker", systemImage: "circle.dotted")
                            .foregroundColor(store.showMaskOverlay ? .orange : .primary)
                    }.disabled(store.recipe.aiMasks.isEmpty).help("Vis AI-masker")
                }
                ToolbarItem(id: "n_gleord", placement: .navigation) {
                    Button(action: { showKeywordManager.toggle() }) {
                        Label("Nøgleord", systemImage: "tag")
                            .foregroundColor(showKeywordManager ? .accentColor : .primary)
                    }.help("Nøgleord")
                }
                ToolbarItem(id: "importer", placement: .navigation) {
                    Button(action: { store.importFilesFromPanel() }) {
                        Label("Importer", systemImage: "square.and.arrow.down")
                    }.help("Importer fotos (⇧⌘I)")
                }
                ToolbarItem(id: "item_29", placement: .navigation) {
                    Menu {
                        Button("Nyt album") { targetParentFolderID = store.isFolderID(store.selectedAlbumID) ? store.selectedAlbumID : nil; newItemTitle = ""; createSheetMode = 2 }
                        Button("Ny mappe") { targetParentFolderID = store.isFolderID(store.selectedAlbumID) ? store.selectedAlbumID : nil; newItemTitle = ""; createSheetMode = 1 }
                        Button("Nyt smart-album...") { newItemTitle = ""; createSheetMode = 3 }
                        Divider()
                        Button("Bibliotekstjek...") { showLibraryDoctor = true }
                    } label: {
                        Label("Opret", systemImage: "plus")
                    }.help("Opret album, mappe eller smart-album")
                }
                ToolbarItem(id: "item_30", placement: .principal) {
                    Picker("Visning", selection: $activeTab) {
                        Image(systemName: "square.grid.2x2").tag(0).help("Grid (G)")
                        Image(systemName: "map").tag(1).help("Kort (V)")
                    }.pickerStyle(.segmented).frame(width: 68)
                }
                ToolbarItem(id: "item_31", placement: .primaryAction) {
                    Menu {
                        Picker("Sorter efter", selection: $store.sortCriterion) {
                            Text("Capture Date").tag(0); Text("Date Added").tag(1); Text("Filename").tag(2)
                        }
                        Divider()
                        Button(action: { store.sortAscending.toggle(); store.loadAssets() }) {
                            Label(store.sortAscending ? "Ascending (Oldest First)" : "Descending (Newest First)", systemImage: store.sortAscending ? "arrow.up" : "arrow.down")
                        }
                    } label: { Label("Sortering", systemImage: "arrow.up.arrow.down") }
                    .onChange(of: store.sortCriterion) { store.loadAssets() }.help("Sortering")
                }
                ToolbarItem(id: "split_visning", placement: .primaryAction) {
                    Button(action: { splitCompare.toggle(); if splitCompare { showBefore = false } }) {
                        Label("Split View", systemImage: "square.split.2x1")
                            .foregroundColor(splitCompare ? .orange : .primary)
                    }.help("Split View (\\)")
                }
                ToolbarItem(id: "f_r_efter", placement: .primaryAction) {
                    Button(action: { showBefore.toggle(); if showBefore { splitCompare = false } }) {
                        Label("Before/After", systemImage: "rectangle.on.rectangle")
                            .foregroundColor(showBefore ? .orange : .primary)
                    }.help("Before/After (M)")
                }
                ToolbarItem(id: "zoom_100", placement: .primaryAction) {
                    Button(action: { isLoupeZoom.toggle() }) {
                        Label("100% Zoom", systemImage: "plus.magnifyingglass")
                            .foregroundColor(isLoupeZoom ? .orange : .primary)
                    }.help("100% Zoom (Z)")
                }
                ToolbarItem(id: "filmstrip_toggle", placement: .primaryAction) {
                    Button(action: { showFilmstrip.toggle() }) {
                        Label("Filmstrip", systemImage: "rectangle.split.1x2")
                            .foregroundColor(showFilmstrip ? .orange : .primary)
                    }.help("Filmstrip")
                }
                ToolbarItem(id: "lift", placement: .primaryAction) {
                    Button(action: { if let a = store.selectedAsset { store.liftFromAsset(a) } }) {
                        Label("Lift", systemImage: "eyedropper")
                    }.disabled(store.selectedAsset == nil).help("Lift")
                }
                ToolbarItem(id: "stamp", placement: .primaryAction) {
                    Button(action: { store.stampToSelectedAssets() }) {
                        Label("Stamp", systemImage: "paintbrush.pointed")
                    }.disabled(store.liftedRecipe == nil).help("Stamp")
                }
                ToolbarItem(id: "aspektforhold", placement: .primaryAction) {
                    Menu {
                        Button("Original (free)") { store.applyAspectCrop(ratio: 0) }
                        Button("Square (1:1)") { store.applyAspectCrop(ratio: 1.0) }
                        Button("16:9 Widescreen") { store.applyAspectCrop(ratio: 16.0 / 9.0) }
                        Button("4:3 Standard") { store.applyAspectCrop(ratio: 4.0 / 3.0) }
                        Button("3:2 (35mm)") { store.applyAspectCrop(ratio: 3.0 / 2.0) }
                    } label: {
                        Label("Aspect Ratio", systemImage: "aspectratio")
                    }.help("Aspect Ratio")
                }
                ToolbarItem(id: "del", placement: .primaryAction) {
                    Button(action: { store.shareSelectedAssets() }) { Label("Del", systemImage: "square.and.arrow.up") }
                        .disabled(store.selectedAsset == nil && store.selectedAssetIDs.isEmpty).help("Del (⌥⌘S)")
                }
                ToolbarItem(id: "eksporter", placement: .primaryAction) {
                    Button(action: { store.showExportDialog() }) { Label("Eksporter", systemImage: "square.and.arrow.up.on.square") }
                        .disabled(store.selectedAsset == nil && store.selectedAssetIDs.isEmpty).help("Eksporter (⌘E)")
                }
                ToolbarItem(id: "sidepanel", placement: .primaryAction) {
                    Button(action: { withAnimation(.easeInOut(duration: 0.16)) { showRightInspector.toggle() } }) {
                        Label("Sidepanel", systemImage: "sidebar.right").foregroundColor(showRightInspector ? .accentColor : .primary)
                    }.help("Vis/skjul sidepanel (⌘I)")
                }
            }
            .searchable(text: $searchQuery, placement: .toolbar, prompt: "Search photos, places, people...")
            // Cmd-F set a FocusState that no field was bound to, so the search box never took
            // focus. `.searchable` owns its own field; activating search is how it is focused.
            .onReceive(NotificationCenter.default.publisher(for: NSNotification.Name("FocusSearchField"))) { _ in
                NSApp.keyWindow?.makeFirstResponder(nil)
                NSApp.sendAction(#selector(NSResponder.performTextFinderAction(_:)), to: nil, from: nil)
                for item in NSApp.keyWindow?.toolbar?.items ?? [] {
                    if let search = item as? NSSearchToolbarItem {
                        search.beginSearchInteraction()
                        search.searchField.becomeFirstResponder()
                        return
                    }
                }
            }
            .toolbarRole(.editor)
            .toolbar(id: "PhotoCommanderToolbar_v3_extra") {
                ToolbarItem(id: "light_table", placement: .primaryAction) {
                    Menu {
                        Button(action: { showLightTableSheet = true }) { Label("Light Table", systemImage: "square.grid.3x3.topleft.filled") }
                        Button(action: { showBookStudioSheet = true }) { Label("Fotobog", systemImage: "book.closed") }
                        Button(action: { showSlideshowStudioSheet = true }) { Label("Lysbilledshow", systemImage: "play.rectangle") }
                        Button(action: { showWebJournalSheet = true }) { Label("Webgalleri", systemImage: "globe") }
                        Divider()
                        Button(action: { showExportPresetsSheet = true }) { Label("Eksportforudindstillinger...", systemImage: "slider.horizontal.below.square.and.square.filled") }
                    } label: { Label("Projects", systemImage: "sparkles.rectangle.stack") }
                    .disabled(store.assets.isEmpty).help("Opret projekter")
                }
                ToolbarItem(id: "keywords", placement: .primaryAction) {
                    Menu {
                        Button(action: { showKeywordManager.toggle() }) { Label("Keywords", systemImage: "tag") }
                        Button(action: { showProToolsSheet = true }) { Label("Pro Tools", systemImage: "wrench.and.screwdriver") }.disabled(store.selectedAsset == nil)
                        Button(action: { showFilmstrip.toggle() }) { Label(showFilmstrip ? "Skjul filmstrip" : "Vis filmstrip", systemImage: "rectangle.split.1x2") }
                        Button(action: { showHUD.toggle() }) { Label(showHUD ? "Skjul EXIF HUD" : "Vis EXIF HUD (H)", systemImage: "info.circle") }
                        Button(action: { appearanceMode = (appearanceMode == 2 ? 1 : 2) }) { Label(appearanceMode == 2 ? "Switch to Dark Theme" : "Switch to Light Theme", systemImage: appearanceMode == 2 ? "moon" : "sun.max") }
                        Button(action: { toggleFullScreen() }) { Label(isFullScreen ? "Exit Full Screen" : "Full Screen (F)", systemImage: "arrow.up.left.and.arrow.down.right") }
                        Divider()
                        Button(action: { if let a = store.selectedAsset { store.liftFromAsset(a) } }) { Label("Kopier justeringer", systemImage: "eyedropper") }.disabled(store.selectedAsset == nil)
                        Button(action: { store.stampToSelectedAssets() }) { Label("Paste Adjustments", systemImage: "paintbrush.pointed") }.disabled(store.liftedRecipe == nil)
                        Button(action: { store.autoStackSimilarWithML() }) { Label("ML Auto-stak ens billeder", systemImage: "square.stack.3d.up") }
                    } label: { Label("More", systemImage: "ellipsis.circle") }.help("Flere værktøjer")
                }
            }
    }
}
