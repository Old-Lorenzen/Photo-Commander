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
    let toggleFullScreen: () -> Void

    private var isPointerActive: Bool {
        store.activeBrushTool == 0 && !store.isPickingWhiteBalance && !showApertureLoupe && !isLoupeZoom && !showSpiritLevel
    }

    func body(content: Content) -> some View {
        content
            .searchable(text: $searchQuery, placement: .toolbar, prompt: "Søg i fotos, steder, personer...")
            .toolbar(id: "PhotoCommanderMainToolbar_v2") {
                ToolbarItem(id: "pc.import", placement: .navigation) {
                    Button(action: { store.importFilesFromPanel() }) {
                        Label("Importer", systemImage: "square.and.arrow.down")
                    }.help("Importer fotos (⇧⌘I)")
                }
                ToolbarItem(id: "pc.newCollection", placement: .navigation) {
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
                ToolbarItem(id: "pc.projects", placement: .navigation) {
                    Menu {
                        Button(action: { showLightTableSheet = true }) { Label("Light Table", systemImage: "square.grid.3x3.topleft.filled") }
                        Button(action: { showBookStudioSheet = true }) { Label("Fotobog", systemImage: "book.closed") }
                        Button(action: { showSlideshowStudioSheet = true }) { Label("Lysbilledshow", systemImage: "play.rectangle") }
                        Button(action: { showWebJournalSheet = true }) { Label("Webgalleri", systemImage: "globe") }
                        Divider()
                        Button(action: { showExportPresetsSheet = true }) { Label("Eksportforudindstillinger...", systemImage: "slider.horizontal.below.square.and.square.filled") }
                    } label: {
                        Label("Projekter", systemImage: "sparkles.rectangle.stack")
                    }.disabled(store.assets.isEmpty).help("Opret projekter")
                }
                ToolbarItem(id: "pc.tool.pointer", placement: .principal) {
                    Button(action: { store.activeBrushTool = 0; store.isPickingWhiteBalance = false }) {
                        Label("Markør", systemImage: "cursorarrow").foregroundColor(isPointerActive ? .accentColor : .primary)
                    }.help("Markør")
                }
                ToolbarItem(id: "pc.tool.zoom", placement: .principal) {
                    Menu {
                        Button(action: { isEditing = true; showApertureLoupe.toggle() }) { Label(showApertureLoupe ? "Skjul lup (L)" : "Vis lup (L)", systemImage: "loupe") }
                        Button(action: { isEditing = true; isLoupeZoom.toggle() }) { Label(isLoupeZoom ? "Tilpas til skærm (Z)" : "100% zoom (Z)", systemImage: "plus.magnifyingglass") }
                    } label: {
                        Label("Zoom & Lup", systemImage: isLoupeZoom ? "plus.magnifyingglass" : "magnifyingglass").foregroundColor((showApertureLoupe || isLoupeZoom) ? .accentColor : .primary)
                    }.help("Zoom & Lup")
                }
                ToolbarItem(id: "pc.tool.crop", placement: .principal) {
                    Menu {
                        Button(action: { isEditing = true; store.smartAutoCropWithSaliency() }) { Label("Smart auto-beskæring (⌥⌘C)", systemImage: "crop") }
                        Button(action: { isEditing = true; showSpiritLevel.toggle() }) { Label(showSpiritLevel ? "Skjul vaterpas" : "Vaterpas", systemImage: "level") }
                    } label: {
                        Label("Beskær", systemImage: "crop").foregroundColor(showSpiritLevel ? .accentColor : .primary)
                    }.disabled(store.selectedAsset == nil).help("Beskær & ret op")
                }
                ToolbarItem(id: "pc.tool.wb", placement: .principal) {
                    Button(action: { isEditing = true; store.isPickingWhiteBalance.toggle() }) {
                        Label("Hvidbalance", systemImage: "eyedropper.halffull").foregroundColor(store.isPickingWhiteBalance ? .accentColor : .primary)
                    }.disabled(store.selectedAsset == nil).help("Hvidbalance-pipette")
                }
                ToolbarItem(id: "pc.tool.retouch", placement: .principal) {
                    Menu {
                        Button(action: { isEditing = true; store.activeBrushTool = (store.activeBrushTool == 1 ? 0 : 1) }) { Label("Pletfjerning (X)", systemImage: "bandage") }
                        Button(action: { isEditing = true; store.autoDetectDust() }) { Label("Fjern sensorstøv automatisk", systemImage: "wand.and.stars") }
                    } label: {
                        Label("Retouchering", systemImage: "bandage").foregroundColor(store.activeBrushTool == 1 ? .accentColor : .primary)
                    }.disabled(store.selectedAsset == nil).help("Retouchering")
                }
                ToolbarItem(id: "pc.tool.maskOverlay", placement: .principal) {
                    Button(action: {
                        if store.selectedMaskID == nil { store.selectedMaskID = store.recipe.aiMasks.first?.id }
                        store.showMaskOverlay.toggle()
                        store.renderPreview()
                    }) {
                        Label("Maske-overlay", systemImage: store.showMaskOverlay ? "eye.fill" : "eye")
                            .foregroundColor(store.showMaskOverlay ? .orange : .primary)
                    }.disabled(store.recipe.aiMasks.isEmpty).help("Vis/skjul AI-maskeoverlay (O)")
                }
                ToolbarItem(id: "pc.tool.brushes", placement: .principal) {
                    Menu {
                        Button(action: { isEditing = true; showRightInspector = true; store.activeBrushTool = 2 }) { Label("Justeringspensel (B)", systemImage: "paintbrush") }
                        Button(action: { isEditing = true; showRightInspector = true; store.selectedBrushEffect = .dodge; store.activeBrushTool = 2 }) { Label("Lysne (Dodge)", systemImage: "sun.max") }
                        Button(action: { isEditing = true; showRightInspector = true; store.selectedBrushEffect = .burn; store.activeBrushTool = 2 }) { Label("Mørkne (Burn)", systemImage: "moon") }
                        Button(action: { isEditing = true; showRightInspector = true; store.selectedBrushEffect = .cleanUp; store.activeBrushTool = 2; if store.brushRadius < 0.035 { store.brushRadius = 0.045 } }) { Label("AI Visk ud", systemImage: "eraser") }
                        Divider()
                        Button(action: { isEditing = true; store.addAIMask(type: .subject) }) { Label("AI Motiv-maske (⇧⌘M)", systemImage: "person.crop.rectangle") }
                    } label: {
                        Label("Pensler & Masker", systemImage: store.selectedBrushEffect == .cleanUp && store.activeBrushTool == 2 ? "eraser" : "paintbrush").foregroundColor(store.activeBrushTool == 2 ? .accentColor : .primary)
                    }.disabled(store.selectedAsset == nil).help("Pensler & AI-masker")
                }
                ToolbarItem(id: "pc.viewMode", placement: .primaryAction) {
                    Picker("Visning", selection: $activeTab) {
                        Image(systemName: "square.grid.2x2").tag(0).help("Grid (G)")
                        Image(systemName: "map").tag(1).help("Kort (V)")
                    }.pickerStyle(.segmented).frame(width: 68)
                }
                ToolbarItem(id: "pc.editToggle", placement: .primaryAction) {
                    Button(action: { if store.selectedAsset != nil { isEditing.toggle(); if isEditing { showRightInspector = true } } }) {
                        Label("Rediger", systemImage: "slider.horizontal.3").foregroundColor(isEditing ? .accentColor : .primary)
                    }.disabled(store.selectedAsset == nil).help("Rediger foto (Return)")
                }
                ToolbarItem(id: "pc.sort", placement: .primaryAction) {
                    Menu {
                        Picker("Sorter efter", selection: $store.sortCriterion) {
                            Text("Optagelsesdato").tag(0); Text("Tilføjet dato").tag(1); Text("Filnavn").tag(2)
                        }
                        Divider()
                        Button(action: { store.sortAscending.toggle(); store.loadAssets() }) {
                            Label(store.sortAscending ? "Stigende (Ældste først)" : "Faldende (Nyeste først)", systemImage: store.sortAscending ? "arrow.up" : "arrow.down")
                        }
                    } label: { Label("Sortering", systemImage: "arrow.up.arrow.down") }
                    .onChange(of: store.sortCriterion) { store.loadAssets() }.help("Sortering")
                }
                ToolbarItem(id: "pc.share", placement: .primaryAction) {
                    Button(action: { store.shareSelectedAssets() }) { Label("Del", systemImage: "square.and.arrow.up") }
                        .disabled(store.selectedAsset == nil && store.selectedAssetIDs.isEmpty).help("Del (⌥⌘S)")
                }
                ToolbarItem(id: "pc.export", placement: .primaryAction) {
                    Button(action: { store.showExportDialog() }) { Label("Eksporter", systemImage: "square.and.arrow.up.on.square") }
                        .disabled(store.selectedAsset == nil && store.selectedAssetIDs.isEmpty).help("Eksporter (⌘E)")
                }
                ToolbarItem(id: "pc.lift", placement: .primaryAction, showsByDefault: false) {
                    Button(action: { if let a = store.selectedAsset { store.liftFromAsset(a) } }) { Label("Kopier justeringer", systemImage: "eyedropper") }
                        .disabled(store.selectedAsset == nil).help("Kopier justeringer")
                }
                ToolbarItem(id: "pc.stamp", placement: .primaryAction, showsByDefault: false) {
                    Button(action: { store.stampToSelectedAssets() }) { Label("Indsæt justeringer", systemImage: "paintbrush.pointed") }
                        .disabled(store.liftedRecipe == nil).help("Indsæt justeringer")
                }
                ToolbarItem(id: "pc.autoStack", placement: .primaryAction, showsByDefault: false) {
                    Button(action: { store.autoStackSimilarWithML() }) { Label("Auto-stak", systemImage: "square.stack.3d.up") }.help("ML Auto-stak ens billeder")
                }
                ToolbarItem(id: "pc.keywords", placement: .primaryAction, showsByDefault: false) {
                    Button(action: { showKeywordManager.toggle() }) { Label("Nøgleord", systemImage: "tag").foregroundColor(showKeywordManager ? .accentColor : .primary) }.help("Nøgleord (⌘K)")
                }
                ToolbarItem(id: "pc.proTools", placement: .primaryAction, showsByDefault: false) {
                    Button(action: { showProToolsSheet = true }) { Label("Pro-værktøjer", systemImage: "wrench.and.screwdriver") }.disabled(store.selectedAsset == nil).help("Pro-værktøjer")
                }
                ToolbarItem(id: "pc.filmstrip", placement: .primaryAction, showsByDefault: false) {
                    Button(action: { showFilmstrip.toggle() }) { Label("Filmstrip", systemImage: "rectangle.split.1x2").foregroundColor(showFilmstrip ? .accentColor : .primary) }.help("Vis/skjul filmstrip")
                }
                ToolbarItem(id: "pc.hud", placement: .primaryAction, showsByDefault: false) {
                    Button(action: { showHUD.toggle() }) { Label("EXIF HUD", systemImage: "info.circle").foregroundColor(showHUD ? .accentColor : .primary) }.help("Vis/skjul EXIF HUD (H)")
                }
                ToolbarItem(id: "pc.theme", placement: .primaryAction, showsByDefault: false) {
                    Button(action: { appearanceMode = (appearanceMode == 2 ? 1 : 2) }) { Label("Tema", systemImage: appearanceMode == 2 ? "moon" : "sun.max") }.help("Skift tema")
                }
                ToolbarItem(id: "pc.fullScreen", placement: .primaryAction, showsByDefault: false) {
                    Button(action: { toggleFullScreen() }) { Label("Fuld skærm", systemImage: "arrow.up.left.and.arrow.down.right") }.help("Fuld skærm (F)")
                }
                ToolbarItem(id: "pc.health", placement: .navigation, showsByDefault: false) {
                    Button(action: { showLibraryDoctor = true }) { Label("Bibliotekstjek", systemImage: "stethoscope") }.help("Bibliotekstjek")
                }
                ToolbarItem(id: "pc.moreMenu", placement: .primaryAction) {
                    Menu {
                        Button(action: { if let a = store.selectedAsset { store.liftFromAsset(a) } }) { Label("Kopier justeringer", systemImage: "eyedropper") }.disabled(store.selectedAsset == nil)
                        Button(action: { store.stampToSelectedAssets() }) { Label("Indsæt justeringer", systemImage: "paintbrush.pointed") }.disabled(store.liftedRecipe == nil)
                        Divider()
                        Button(action: { store.autoStackSimilarWithML() }) { Label("ML Auto-stak ens billeder", systemImage: "square.stack.3d.up") }
                        Button(action: { showKeywordManager.toggle() }) { Label("Nøgleord (⌘K)", systemImage: "tag") }
                        Button(action: { showProToolsSheet = true }) { Label("Pro-værktøjer", systemImage: "wrench.and.screwdriver") }.disabled(store.selectedAsset == nil)
                        Divider()
                        Menu("Åbn i eksternt program") {
                            ForEach(store.installedExternalEditors(), id: \.1) { appName, appURL in Button(appName) { store.editSelectedWithExternalApp(appURL: appURL) } }
                            Divider()
                            Button("Vælg program...") { store.editSelectedWithExternalApp(appURL: nil) }
                        }.disabled(store.selectedAsset == nil)
                        Divider()
                        Button(action: { showFilmstrip.toggle() }) { Label(showFilmstrip ? "Skjul filmstrip" : "Vis filmstrip", systemImage: "rectangle.split.1x2") }
                        Button(action: { showHUD.toggle() }) { Label(showHUD ? "Skjul EXIF HUD" : "Vis EXIF HUD (H)", systemImage: "info.circle") }
                        Button(action: { appearanceMode = (appearanceMode == 2 ? 1 : 2) }) { Label(appearanceMode == 2 ? "Skift til Mørkt tema" : "Skift til Lyst tema", systemImage: appearanceMode == 2 ? "moon" : "sun.max") }
                        Button(action: { toggleFullScreen() }) { Label(isFullScreen ? "Afslut fuld skærm" : "Fuld skærm (F)", systemImage: "arrow.up.left.and.arrow.down.right") }
                        Divider()
                        Button(action: { NSApp.sendAction(#selector(NSToolbar.runCustomizationPalette(_:)), to: nil, from: nil) }) { Label("Tilpas værktøjslinje...", systemImage: "slider.horizontal.below.rectangle") }
                    } label: { Label("Mere", systemImage: "ellipsis.circle") }.help("Flere værktøjer")
                }
                ToolbarItem(id: "pc.inspector", placement: .primaryAction) {
                    Button(action: { withAnimation(.easeInOut(duration: 0.16)) { showRightInspector.toggle() } }) {
                        Label("Sidepanel", systemImage: "sidebar.right").foregroundColor(showRightInspector ? .accentColor : .primary)
                    }.help("Vis/skjul sidepanel (⌘I)")
                }
            }
            .toolbarRole(.editor)
    }
}
