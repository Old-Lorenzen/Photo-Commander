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
    @State private var showVisualLookUpHUD: Bool = false
    @Binding var activeTab: Int
    @Binding var showRightInspector: Bool
    @Binding var showPhotoCommanderLoupe: Bool
    @Binding var isLoupeZoom: Bool
    @Binding var showSpiritLevel: Bool
    @Binding var showCropOverlay: Bool
    @Binding var showFilmstrip: Bool
    @Binding var showKeywordManager: Bool
    @Binding var showProToolsSheet: Bool
    @Binding var showHUD: Bool
    @Binding var appearanceMode: Int
    @Binding var isFullScreen: Bool
    @Binding var splitCompare: Bool
    @Binding var showBefore: Bool
    let toggleFullScreen: () -> Void

    @AppStorage("autoAdvanceOnRate") private var autoAdvanceOnRate: Bool = true

    private var ratingFilterTitle: String {
        switch store.exactRatingFilter {
        case 0: return "No stars"
        case 1...5: return String(repeating: "★", count: store.exactRatingFilter)
        case 6: return "Rejected"
        default: return "Filter"
        }
    }

    private var sortHelpText: String {
        let name: String
        switch store.sortCriterion {
        case 1: name = "Edit Date"
        case 2: name = "File Name"
        case 3: name = "Date Added"
        default: name = "Capture Date & Time"
        }
        return "Sort by: \(name) (\(store.sortAscending ? "Ascending" : "Descending"))"
    }

    private func rotateHelp(_ dir: String) -> String {
        let n = store.isAllSelected ? (store.filteredGridAssets.isEmpty && store.exactRatingFilter < 0 ? store.assets.count : store.filteredGridAssets.count) : max(store.selectedAssetIDs.count, store.selectedAsset != nil ? 1 : 0)
        let key = dir == "left" ? "⌘R" : "⌥⌘R"
        return n > 1 ? "Rotate \(n) photos \(dir) (\(key))"
                     : "Rotate \(dir) (\(key))"
    }

    func body(content: Content) -> some View {
        content
            .toolbar(id: "PhotoCommanderToolbar_v5") {
                ToolbarItem(id: "roter_venstre", placement: .navigation) {
                    Button(action: { store.rotate90CCW() }) {
                        Label("Rotate Left", systemImage: "rotate.left")
                    }.disabled(store.selectedAsset == nil && store.selectedAssetIDs.isEmpty).help(rotateHelp("left"))
                }
                ToolbarItem(id: "roter_hoejre", placement: .navigation) {
                    Button(action: { store.rotate90CW() }) {
                        Label("Rotate Right", systemImage: "rotate.right")
                    }.disabled(store.selectedAsset == nil && store.selectedAssetIDs.isEmpty).help(rotateHelp("right"))
                }
                ToolbarItem(id: "beskaer_menu", placement: .navigation) {
                    Menu {
                        Button(action: {
                            if let sel = store.selectedAsset, store.proxyCIImage == nil { store.selectAsset(sel) }
                            isEditing = true; activeTab = 0
                            store.autoStraightenHorizon()
                        }) {
                            Label("Auto Straighten Horizon", systemImage: "wand.and.rays")
                        }
                        Button(action: { if let sel = store.selectedAsset, store.proxyCIImage == nil { store.selectAsset(sel) }; isEditing = true; activeTab = 0; showSpiritLevel.toggle() }) {
                            Label(showSpiritLevel ? "Hide Spirit Level" : "Spirit Level & Grid...", systemImage: "level")
                        }
                        Button(action: { if let sel = store.selectedAsset, store.proxyCIImage == nil { store.selectAsset(sel) }; isEditing = true; activeTab = 0; showCropOverlay.toggle() }) { Label("Freehand Crop on Canvas...", systemImage: "crop") }
                        Divider()
                        Button("Reset Crop (Original)") { if let sel = store.selectedAsset, store.proxyCIImage == nil { store.selectAsset(sel) }; isEditing = true; activeTab = 0; store.applyAspectCrop(ratio: nil) }
                        Button("Square (1:1)") { if let sel = store.selectedAsset, store.proxyCIImage == nil { store.selectAsset(sel) }; isEditing = true; activeTab = 0; store.applyAspectCrop(ratio: 1.0) }
                        Button("16:9 Widescreen") { if let sel = store.selectedAsset, store.proxyCIImage == nil { store.selectAsset(sel) }; isEditing = true; activeTab = 0; store.applyAspectCrop(ratio: 16.0 / 9.0) }
                        Button("4:3 Standard") { if let sel = store.selectedAsset, store.proxyCIImage == nil { store.selectAsset(sel) }; isEditing = true; activeTab = 0; store.applyAspectCrop(ratio: 4.0 / 3.0) }
                        Button("3:2 (35mm)") { if let sel = store.selectedAsset, store.proxyCIImage == nil { store.selectAsset(sel) }; isEditing = true; activeTab = 0; store.applyAspectCrop(ratio: 3.0 / 2.0) }
                    } label: {
                        Label("Crop", systemImage: "crop")
                            .foregroundColor(showSpiritLevel ? .orange : .primary)
                    }.disabled(store.selectedAsset == nil).help("Crop, straighten, and aspect ratio")
                }
                ToolbarItem(id: "auto_straighten", placement: .navigation) {
                    Button(action: {
                        if let sel = store.selectedAsset, store.proxyCIImage == nil {
                            store.selectAsset(sel)
                            DispatchQueue.main.asyncAfter(deadline: .now() + 0.35) { store.autoStraightenHorizon() }
                        } else {
                            store.autoStraightenHorizon()
                        }
                        isEditing = true; activeTab = 0
                    }) {
                        Label("Auto Straighten", systemImage: "level")
                    }.disabled(store.selectedAsset == nil).help("Auto-Straighten Horizon (⌥⌘L)")
                }
                ToolbarItem(id: "auto_forbedring", placement: .navigation) {
                    Button(action: { store.autoEnhance() }) {
                        Label("Auto Enhance", systemImage: "wand.and.stars")
                    }.disabled(store.selectedAsset == nil).help("Auto Enhance (⌘U)")
                }
                ToolbarItem(id: "hvidbalance", placement: .navigation) {
                    Button(action: { if let sel = store.selectedAsset, store.proxyCIImage == nil { store.selectAsset(sel) }; isEditing = true; activeTab = 0; store.activeBrushTool = 0; store.activeCanvasPicker = .none; store.isPickingWhiteBalance.toggle() }) {
                        Label("White Balance", systemImage: "eyedropper.halffull")
                            .foregroundColor(store.isPickingWhiteBalance ? .orange : .primary)
                    }.disabled(store.selectedAsset == nil).help("White Balance eyedropper")
                }
                ToolbarItem(id: "ai_menu", placement: .navigation) {
                    Menu {
                        Button(action: { store.autoStackSimilarWithML() }) {
                            Label("ML Auto-Stack Similar Photos", systemImage: "square.stack.3d.up")
                        }
                        Divider()
                        Button(action: { NotificationCenter.default.post(name: Notification.Name("OpenAIModelsSheet"), object: nil) }) {
                            Label("AI Models...", systemImage: "cpu")
                        }
                    } label: {
                        Label("AI", systemImage: "sparkles")
                    }.help("AI tools & models")
                }
                ToolbarItem(id: "auto_dust", placement: .navigation) {
                    Button(action: {
                        if !isEditing && store.effectiveSelectedCount > 1 {
                            store.batchAutoDetectDust()
                        } else if let sel = store.selectedAsset {
                            if store.proxyCIImage == nil { store.selectAsset(sel) }
                            isEditing = true
                            activeTab = 0
                            showRightInspector = true
                            inspectorTab = .adjustments
                            store.autoDetectDust()
                        }
                    }) {
                        Label("Auto Dust", systemImage: "wand.and.stars")
                    }
                    .disabled(store.selectedAsset == nil && store.selectedAssetIDs.isEmpty)
                    .help("Auto-Remove Sensor Dust")
                }
                ToolbarItem(id: "bibliotek_menu", placement: .navigation) {
                    Menu {
                        Button(action: { store.importFilesFromPanel() }) { Label("Import Photos (⇧⌘I)", systemImage: "square.and.arrow.down") }
                        Divider()
                        Button("New Album") { targetParentFolderID = store.isFolderID(store.selectedAlbumID) ? store.selectedAlbumID : nil; newItemTitle = ""; createSheetMode = 2 }
                        Button("New Folder") { targetParentFolderID = store.isFolderID(store.selectedAlbumID) ? store.selectedAlbumID : nil; newItemTitle = ""; createSheetMode = 1 }
                        Button("New Smart Album...") { newItemTitle = ""; createSheetMode = 3 }
                        Divider()
                        Button(action: { showKeywordManager.toggle() }) { Label("Keywords", systemImage: "tag") }
                        Button(action: { store.renderAlbumPreviews(forceRebuild: false) }) { Label("Render Album Previews", systemImage: "photo.stack") }
                        Button(action: { store.renderAlbumPreviews(forceRebuild: true) }) { Label("Rebuild All Previews in Album", systemImage: "arrow.clockwise.circle") }
                        Divider()
                        Button(action: { showLibraryDoctor = true }) { Label("Library Doctor...", systemImage: "stethoscope") }
                        Button("Smart Album Editor...") { NotificationCenter.default.post(name: Notification.Name("OpenSmartAlbumEditor"), object: nil) }
                        Button("Import to Destination...") { NotificationCenter.default.post(name: Notification.Name("OpenImportDestination"), object: nil) }
                    } label: {
                        Label("Create", systemImage: "plus")
                    }
                }

                ToolbarItem(id: "visning_tab", placement: .principal) {
                    HStack(spacing: 10) {
                        Menu {
                            if store.exactRatingFilter >= 0 {
                                Button { store.exactRatingFilter = -1 } label: {
                                    Label("Reset Filter", systemImage: "arrow.uturn.backward.circle")
                                }
                                Divider()
                            }
                            Section("Show Photos") {
                                Button { store.exactRatingFilter = -1 } label: {
                                    Label(store.exactRatingFilter == -1 ? "All Photos ✓" : "All Photos", systemImage: "photo.on.rectangle")
                                }
                                Button { store.exactRatingFilter = 0 } label: {
                                    Label(store.exactRatingFilter == 0 ? "No stars ✓" : "No stars", systemImage: "star.slash")
                                }
                            }
                            Section("Stars") {
                                ForEach(1...5, id: \.self) { stars in
                                    Button { store.exactRatingFilter = stars } label: {
                                        let starsText = String(repeating: "★", count: stars) + String(repeating: "☆", count: 5 - stars)
                                        Text("\(starsText)\(store.exactRatingFilter == stars ? "  ✓" : "")")
                                    }
                                }
                            }
                            Divider()
                            Button(role: .destructive) { store.exactRatingFilter = 6 } label: {
                                Label(store.exactRatingFilter == 6 ? "Rejected ✓" : "Rejected", systemImage: "xmark.circle")
                            }
                            Divider()
                            Button { autoAdvanceOnRate.toggle() } label: {
                                Label(autoAdvanceOnRate ? "Auto-Advance After Rating ✓" : "Auto-Advance After Rating", systemImage: "forward.frame")
                            }
                        } label: {
                            Label(ratingFilterTitle, systemImage: store.exactRatingFilter >= 0 ? "line.3.horizontal.decrease.circle.fill" : "line.3.horizontal.decrease.circle")
                                .labelStyle(.titleAndIcon)
                                .foregroundColor(store.exactRatingFilter >= 0 ? .orange : .primary)
                        }.fixedSize().help("Filter by rating (0–5 stars or rejected)")
                        Button { autoAdvanceOnRate.toggle() } label: {
                            Label("Auto-Advance", systemImage: autoAdvanceOnRate ? "forward.frame.fill" : "forward.frame")
                                .labelStyle(.titleAndIcon)
                                .foregroundColor(autoAdvanceOnRate ? .orange : .secondary)
                        }
                        .buttonStyle(.bordered)
                        .tint(autoAdvanceOnRate ? .orange : .gray)
                        .controlSize(.small)
                        .fixedSize()
                        .help(autoAdvanceOnRate ? "Auto-Advance is ON — rating or rejecting jumps to the next photo (click to turn off)" : "Auto-Advance is OFF — stay on the current photo after rating (click to turn on)")
                        Menu {
                            Section("Sort By") {
                                Button { store.sortCriterion = 0; store.invalidateAlbumCache(for: store.selectedAlbumID); store.loadAssets() } label: {
                                    Label(store.sortCriterion == 0 ? "Capture Date & Time ✓" : "Capture Date & Time", systemImage: "camera.aperture")
                                }
                                Button { store.sortCriterion = 1; store.invalidateAlbumCache(for: store.selectedAlbumID); store.loadAssets() } label: {
                                    Label(store.sortCriterion == 1 ? "Edit Date ✓" : "Edit Date", systemImage: "slider.horizontal.3")
                                }
                                Button { store.sortCriterion = 3; store.invalidateAlbumCache(for: store.selectedAlbumID); store.loadAssets() } label: {
                                    Label(store.sortCriterion == 3 ? "Date Added ✓" : "Date Added", systemImage: "calendar.badge.plus")
                                }
                                Button { store.sortCriterion = 2; store.invalidateAlbumCache(for: store.selectedAlbumID); store.loadAssets() } label: {
                                    Label(store.sortCriterion == 2 ? "File Name ✓" : "File Name", systemImage: "textformat.abc")
                                }
                            }
                            Divider()
                            Button {
                                store.sortAscending.toggle()
                                store.invalidateAlbumCache(for: store.selectedAlbumID)
                                store.loadAssets()
                            } label: {
                                Label(store.sortAscending ? "Order: Oldest / A–Z first" : "Order: Newest / Z–A first", systemImage: store.sortAscending ? "arrow.up" : "arrow.down")
                            }
                        } label: {
                            Image(systemName: store.sortAscending ? "arrow.up.arrow.down" : "arrow.down.arrow.up")
                                .foregroundColor(store.sortCriterion != 0 || !store.sortAscending ? .orange : .primary)
                        }.fixedSize().help(sortHelpText)
                        Button(action: { store.renderAlbumPreviews(forceRebuild: false) }) {
                            HStack(spacing: 4) {
                                if store.exportProgress != nil {
                                    ProgressView().controlSize(.mini)
                                } else {
                                    Image(systemName: "photo.stack")
                                }
                                Text("Render Previews")
                            }
                        }
                        .buttonStyle(.bordered)
                        .controlSize(.small)
                        .disabled(store.assets.isEmpty || store.exportProgress != nil)
                        .help("Build sharp previews for all photos in this album")
                        Picker("View", selection: $activeTab) {
                            Image(systemName: "square.grid.2x2").tag(0)
                            Image(systemName: "map").tag(1)
                        }.pickerStyle(.segmented).frame(width: 68)
                    }
                }
                ToolbarItem(id: "visning_menu", placement: .primaryAction) {
                    Menu {
                        Button(splitCompare ? "Split View ✓" : "Split View") { splitCompare.toggle(); if splitCompare { showBefore = false } }
                        Button(showBefore ? "Before/After ✓" : "Before/After") { showBefore.toggle(); if showBefore { splitCompare = false } }
                        Button(showPhotoCommanderLoupe ? "Loupe ✓" : "Loupe (Z)") { showPhotoCommanderLoupe.toggle() }
                        Button(isLoupeZoom ? "100% Zoom ✓" : "100% Zoom") { isLoupeZoom.toggle() }
                        Divider()
                        Button(showFilmstrip ? "Hide Filmstrip" : "Show Filmstrip") { showFilmstrip.toggle() }
                        Button(showHUD ? "Hide EXIF HUD" : "Show EXIF HUD") { showHUD.toggle() }
                        Button(isFullScreen ? "Exit Full Screen" : "Full Screen") { toggleFullScreen() }
                        Divider()
                        Button(store.preferEmbeddedJPEGOverRAW ? "RAW+JPEG: Use embedded JPEG ✓" : "RAW+JPEG: Use embedded JPEG") { store.preferEmbeddedJPEGOverRAW.toggle() }
                    } label: { Label("View", systemImage: "eye") }
                }
                ToolbarItem(id: "lift_stamp", placement: .primaryAction) {
                    Menu {
                        Button("Copy Adjustments (⇧⌘C)") { if let a = store.selectedAsset { store.liftFromAsset(a) } }.disabled(store.selectedAsset == nil)
                        Button("Paste Adjustments (⇧⌘V)") { store.stampToSelectedAssets() }.disabled(store.liftedRecipe == nil)
                    } label: { Label("Copy/Paste", systemImage: "doc.on.clipboard") }
                }
                ToolbarItem(id: "projekter", placement: .primaryAction) {
                    Menu {
                        Button("Light Table") { showLightTableSheet = true }
                        Button("Photo Book") { showBookStudioSheet = true }
                        Button("Slideshow") { showSlideshowStudioSheet = true }
                        Button("Web Gallery") { showWebJournalSheet = true }
                        Divider()
                        Button("Pro Tools...") { showProToolsSheet = true }.disabled(store.selectedAsset == nil)
                        Button("Export Presets...") { showExportPresetsSheet = true }
                        Button("Stitcher...") { NotificationCenter.default.post(name: Notification.Name("OpenStitcherView"), object: nil) }
                        Button("Help...") { HelpWindowController.shared.show() }
                        Button("Keyboard Shortcuts...") { ShortcutsWindowController.shared.show() }
                        Button(appearanceMode == 2 ? "Switch to Dark Theme" : "Switch to Light Theme") { appearanceMode = (appearanceMode == 2 ? 1 : 2) }
                    } label: { Label("Projects", systemImage: "sparkles.rectangle.stack") }
                }
                ToolbarItem(id: "visual_lookup_badge", placement: .primaryAction) {
                    let hasVLU = !store.visualLookupTags.isEmpty
                    Button(action: {
                        if store.visualLookupTags.isEmpty { store.triggerAutoVisualLookup() }
                        showVisualLookUpHUD.toggle()
                    }) {
                        ZStack(alignment: .topTrailing) {
                            Image(systemName: hasVLU ? "info.circle.fill" : "info.circle")
                                .foregroundColor(hasVLU ? .orange : .secondary)
                            if hasVLU {
                                Image(systemName: "sparkle")
                                    .font(.system(size: 7, weight: .bold))
                                    .foregroundColor(.orange)
                                    .offset(x: 4, y: -3)
                            }
                        }
                    }
                    .disabled(store.selectedAsset == nil)
                    .help(hasVLU ? "Visual Look Up: \(store.visualLookupTags.first?.label ?? "Info available")" : "Visual Look Up & Info")
                    .popover(isPresented: $showVisualLookUpHUD, arrowEdge: .bottom) {
                        VStack(alignment: .leading, spacing: 10) {
                            HStack {
                                Image(systemName: "sparkle.magnifyingglass")
                                    .foregroundColor(.orange)
                                Text("Visual Look Up")
                                    .font(.headline)
                                Spacer()
                                Button("Refresh") {
                                    store.triggerAutoVisualLookup(force: true)
                                }
                                .buttonStyle(.bordered)
                                .controlSize(.mini)
                            }
                            Divider()
                            if store.visualLookupTags.isEmpty {
                                HStack(spacing: 8) {
                                    ProgressView().controlSize(.small)
                                    Text("Analyzing photo subjects...")
                                        .font(.caption)
                                        .foregroundColor(.secondary)
                                }
                                .padding(.vertical, 6)
                            } else {
                                ForEach(Array(store.visualLookupTags.enumerated()), id: \.offset) { _, tag in
                                    HStack(spacing: 8) {
                                        Image(systemName: tag.icon)
                                            .foregroundColor(.orange)
                                            .frame(width: 18)
                                        Text(tag.label)
                                            .font(.system(size: 13, weight: .semibold))
                                        Spacer()
                                        Text("\(tag.confidence)%")
                                            .font(.caption.monospacedDigit())
                                            .foregroundColor(.secondary)
                                    }
                                    .padding(.vertical, 2)
                                }
                                if let topLabel = store.visualLookupTags.first?.label,
                                   let q = topLabel.addingPercentEncoding(withAllowedCharacters: .urlQueryAllowed),
                                   let url = URL(string: "https://en.wikipedia.org/w/index.php?search=\(q)") {
                                    Divider()
                                    Link(destination: url) {
                                        Label("Look up \"\(topLabel)\" on Wikipedia", systemImage: "arrow.up.right.square")
                                            .font(.caption)
                                            .foregroundColor(.orange)
                                    }
                                }
                            }
                            if !store.exifInfo.camera.isEmpty || !store.exifInfo.settings.isEmpty {
                                Divider()
                                VStack(alignment: .leading, spacing: 2) {
                                    if !store.exifInfo.camera.isEmpty {
                                        Text(store.exifInfo.camera).font(.caption.weight(.medium))
                                    }
                                    if !store.exifInfo.settings.isEmpty {
                                        Text(store.exifInfo.settings).font(.caption2).foregroundColor(.secondary)
                                    }
                                }
                            }
                            Divider()
                            HStack {
                                Spacer()
                                Button("Open Full Info Panel") {
                                                        showRightInspector = true
                            inspectorTab = .metadata
                            DispatchQueue.main.asyncAfter(deadline: .now() + 0.08) {
                                NotificationCenter.default.post(name: Notification.Name("OpenVisualLookUpInspector"), object: nil)
                            }
                        }
                        .buttonStyle(.borderedProminent)
                        .tint(.orange)
                                .controlSize(.small)
                            }
                        }
                        .padding(14)
                        .frame(width: 290)
                    }
                }
                ToolbarItem(id: "del", placement: .primaryAction) {
                    Button(action: { store.shareSelectedAssets() }) { Label("Share", systemImage: "square.and.arrow.up") }.disabled(store.selectedAsset == nil && store.selectedAssetIDs.isEmpty)
                }
                ToolbarItem(id: "eksporter", placement: .primaryAction) {
                    Button(action: { store.showExportDialog() }) { Label("Export", systemImage: "square.and.arrow.up.on.square") }.disabled(store.selectedAsset == nil && store.selectedAssetIDs.isEmpty)
                }
                ToolbarItem(id: "sidepanel", placement: .primaryAction) {
                    Button(action: { NotificationCenter.default.post(name: NSNotification.Name("ToggleInspectorPanel"), object: nil); withAnimation(.easeInOut(duration: 0.16)) { showRightInspector.toggle() } }) { Label("Inspector", systemImage: "sidebar.right") }
                }
                ToolbarItem(id: "apple_photos_search", placement: .primaryAction) {
                    ApplePhotosCapsuleSearchBar(query: $searchQuery)
                }
            }
            .toolbarRole(.editor)
    }
}


struct ApplePhotosCapsuleSearchBar: View {
    @Binding var query: String
    @FocusState private var isFocused: Bool

    var body: some View {
        HStack(spacing: 6) {
            Image(systemName: "magnifyingglass")
                .font(.system(size: 12, weight: .medium))
                .foregroundColor(isFocused ? .orange : .secondary)
            TextField("Search", text: $query)
                .textFieldStyle(.plain)
                .font(.system(size: 12.5))
                .frame(width: 210)
                .focused($isFocused)
            if !query.isEmpty {
                Button {
                    query = ""
                } label: {
                    Image(systemName: "xmark.circle.fill")
                        .font(.system(size: 11.5))
                        .foregroundColor(.secondary)
                }
                .buttonStyle(.plain)
            }
        }
        .padding(.horizontal, 11)
        .padding(.vertical, 5)
        .background(Color.white.opacity(0.08), in: Capsule())
        .overlay(Capsule().stroke(isFocused ? Color.orange.opacity(0.85) : Color.white.opacity(0.18), lineWidth: 1))
        .background(
            Button("") { isFocused = true }
                .keyboardShortcut("f", modifiers: .command)
                .frame(width: 0, height: 0)
                .opacity(0)
        )
        .help("Search People, Places, Objects, Keywords, Camera, Dates & Filenames (⌘F)")
    }
}
