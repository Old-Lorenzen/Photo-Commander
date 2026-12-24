import UniformTypeIdentifiers
import LocalAuthentication
import SwiftUI
import Photos
import AVKit

struct FastGridCellView: View, Equatable {
    let asset: PHAsset
    let isSelected: Bool
    let showMultiCheck: Bool
    let displayName: String
    let stackCount: Int?
    let onToggleStack: () -> Void
    let onDoubleTap: () -> Void
    let onSingleTap: () -> Void
    var onRotateLeft: (() -> Void)? = nil
    var onRotateRight: (() -> Void)? = nil
    @State private var hovering = false

    static func == (lhs: FastGridCellView, rhs: FastGridCellView) -> Bool {
        lhs.asset.localIdentifier == rhs.asset.localIdentifier &&
        lhs.isSelected == rhs.isSelected &&
        lhs.showMultiCheck == rhs.showMultiCheck &&
        lhs.displayName == rhs.displayName &&
        lhs.stackCount == rhs.stackCount &&
        lhs.asset.isFavorite == rhs.asset.isFavorite
    }

    var body: some View {
        VStack(spacing: 0) {
            ZStack(alignment: .topTrailing) {
                ThumbnailView(asset: asset).equatable()
                    .padding(5)
                    .background(
                        RoundedRectangle(cornerRadius: 8)
                            .fill(isSelected ? Color.accentColor.opacity(0.16) : Color.white.opacity(0.02))
                    )
                    .overlay(
                        RoundedRectangle(cornerRadius: 8)
                            .stroke(isSelected ? Color.accentColor : Color.white.opacity(0.06), lineWidth: isSelected ? 2.5 : 0.8)
                    )
                HStack(spacing: 3) {
                    if let cnt = stackCount {
                        Button(action: onToggleStack) {
                            Text("\(cnt)")
                                .font(.system(size: 10, weight: .bold).monospacedDigit())
                                .foregroundColor(.black)
                                .padding(.horizontal, 5).padding(.vertical, 2)
                                .background(Capsule().fill(Color.orange))
                        }.buttonStyle(.plain)
                    }
                    if asset.isFavorite { Image(systemName: "heart.fill").font(.caption2).foregroundColor(.red).padding(3).background(Circle().fill(Color.black.opacity(0.7))) }
                    if showMultiCheck { Image(systemName: "checkmark.circle.fill").foregroundColor(.accentColor).background(Circle().fill(Color.black)) }
                }.padding(4)
                // Rotate straight from the thumbnail: the photo under the pointer, or the whole
                // selection when several photos are picked.
            }

        }
        .onHover { hovering = $0 }
        .contentShape(Rectangle())
        .onDrag {
            let st = LibraryStore.shared
            let ids: String
            if let st, st.isAllSelected {
                ids = st.assets.map(\.localIdentifier).joined(separator: ",")
            } else if let st, st.selectedAssetIDs.contains(asset.localIdentifier), st.selectedAssetIDs.count > 1 {
                ids = Array(st.selectedAssetIDs).joined(separator: ",")
            } else {
                ids = asset.localIdentifier
            }
            return NSItemProvider(object: ids as NSString)
        }
        .onTapGesture(count: 2) { onDoubleTap() }
        .onTapGesture(count: 1) { onSingleTap() }
        .contextMenu {
            Button(asset.isFavorite ? "Remove from Favorites" : "Add to Favorites") {
                onSingleTap()
                LibraryStore.shared?.toggleFavorite()
            }
            Divider()
            Button("Rotate Left (⌘R)") {
                if let st = LibraryStore.shared {
                    if !st.selectedAssetIDs.contains(asset.localIdentifier) { onSingleTap() }
                    st.rotate90CCW()
                }
            }
            Button("Rotate Right (⌥⌘R)") {
                if let st = LibraryStore.shared {
                    if !st.selectedAssetIDs.contains(asset.localIdentifier) { onSingleTap() }
                    st.rotate90CW()
                }
            }
            Divider()
            Button("Auto Enhance (⌘E)") {
                onSingleTap()
                LibraryStore.shared?.autoEnhance()
            }
            Button("Copy Adjustments (⇧⌘C)") {
                onSingleTap()
                LibraryStore.shared?.copyAdjustments()
            }
            Button("Paste Adjustments (⇧⌘V)") {
                onSingleTap()
                LibraryStore.shared?.pasteAdjustments()
            }
            Divider()
            Button("Duplicate Photo (⌘D)") {
                onSingleTap()
                LibraryStore.shared?.duplicateSelectedAsset()
            }
            Button("Export Unmodified Original (⇧⌘E)") {
                onSingleTap()
                LibraryStore.shared?.exportUnmodifiedOriginal()
            }
            Button("Print... (⌘P)") {
                onSingleTap()
                LibraryStore.shared?.printSelectedImage()
            }
            Button("Set as Desktop Wallpaper") {
                onSingleTap()
                LibraryStore.shared?.setSelectedAsWallpaper()
            }
            Divider()
            Button("Delete from iCloud Photos", role: .destructive) {
                onSingleTap()
                LibraryStore.shared?.deleteSelectedFromApplePhotos()
            }
        }
    }
}

struct ContentView: View {
    @State private var showExportFormatSheet = false
    @State private var selectedExportFormat: ApertureExportFormat = .jpeg
    @State private var exportJpegQuality: Double = 0.92
    @State private var exportUseDisplayP3: Bool = true
    @State private var isGridDropTargeted = false
    @AppStorage("appearanceMode") private var appearanceMode: Int = 0
    @State private var showShortcutsSheet = false
    @State private var showLicensesSheet = false
    @State private var showKeywordManager = false
    @State private var renameVersionTarget: PhotoVersion? = nil
    @State private var versionRenameDraft = ""
    @ObservedObject var store: LibraryStore
    @State private var isEditing = false
    @State private var didInstallMonitors = false
    @State private var columnVisibility: NavigationSplitViewVisibility = .all
    @State private var showFilmstrip = true
    @State private var expandSidebarPeople = false
    @State private var expandSidebarCategories = false
    @State private var expandMediaTypes = false
    @State private var expandOthers = false
    @State private var expandMemories = false
    @State private var trashUnlocked = false
    @State private var showTrashAuthSheet = false
    @FocusState private var trashPasswordFocused: Bool
    @State private var trashPasswordInput = ""
    @State private var trashPasswordError = false
    @State private var authContext: LAContext? = nil
    @State private var trashImages: [URL] = []
    @State private var thumbSize: Double = 130
    @State private var minRatingFilter: Int = 0
    @State private var quickGridFilter: Int = 0
    @State private var showSurveyMode: Bool = false
    @State private var showPerfCoachPopover: Bool = false
    // Renders write these; keeping them in their own object stops a render from invalidating
    // every view that observes LibraryStore.
    @StateObject private var stats = LibraryStore.RenderStats.shared
    @State private var gridWindowSize: Int = 400
    // Start index of the sliding window into the full asset list. A window that only ever grows
    // pinned the grid at the whole library after the first scroll to the bottom, so every
    // unrelated state change made SwiftUI reconcile tens of thousands of ids.
    @State private var gridWindowStart: Int = 0
    @State private var showProToolsSheet: Bool = false
    @State private var searchQuery: String = ""
    @State private var debouncedSearchTokens: [String] = []
    @State private var searchDebounceTask: Task<Void, Never>? = nil
    @StateObject private var smartSearch = SmartSearchManager.shared
    @FocusState private var isSearchFocused: Bool
    @State private var showSpiritLevel = false
    @State private var visualizeSpots = false
    @State private var inspectorTab: InspectorTab = .adjustments
    @State private var leftInspectorTab: Int = 0
    @State private var showLibraryDoctor: Bool = false
    @State private var showLightTableSheet: Bool = false
    @State private var showBookStudioSheet: Bool = false
    @State private var showSlideshowStudioSheet: Bool = false
    @State private var showWebJournalSheet: Bool = false
    @State private var showExportPresetsSheet: Bool = false

    private var activeProjectAssets: [PHAsset] {
        if !store.selectedAssetIDs.isEmpty {
            let picked = store.assets.filter { store.selectedAssetIDs.contains($0.localIdentifier) }
            if !picked.isEmpty { return picked }
        }
        if let sel = store.selectedAsset { return [sel] }
        return store.assets
    }
    @AppStorage("inspectorSide") private var inspectorSide: String = "left"
    @AppStorage("showTetherTab") private var showTetherTab: Bool = true
    @State private var showRightInspector: Bool = true
    @AppStorage("leftInspectorWidth") private var leftInspectorWidth: Double = 275
    @State private var leftInspectorDragStartWidth: Double? = nil
    @AppStorage("rightInspectorWidth") private var rightInspectorWidth: Double = 295
    @State private var inspectorDragStartWidth: Double? = nil
    @AppStorage("showWelcomeOnLaunch") private var showWelcomeOnLaunch = true
    @State private var showWelcome = false
    @State private var activeTab = 0
    @State private var isFullScreen = false
    @State private var showMemorySlideshow = false
    @State private var showHUD = false
    @State private var showBefore = false
    @State private var splitCompare = false
    @State private var splitPosition: CGFloat = 0.5
    @State private var isLoupeZoom = false
    @State private var showApertureLoupe = false
    @State private var showAutoStackSheet = false
    @State private var showHDRMergeSheet = false
    @State private var showPhotoRenameSheet = false
    @State private var photoRenameText = ""
    @State private var autoStackSeconds: Double = 3.0
    @State private var isDraggingBrush = false
    @State private var createSheetMode = 0
    @State private var newItemTitle = ""
    @State private var newSmartCriterion: SmartCriterion = .favorites
    @State private var newSmartKeyword: String = ""
    @State private var editingSmartID: String? = nil
    @State private var smartRules: [SmartRule] = []
    @State private var smartMatchAll: Bool = true
    @State private var targetParentFolderID: String? = nil
    @State private var renameTargetID: String? = nil
    @State private var renameText: String = ""
    @State private var deleteTarget: DeleteItem? = nil
    @State private var hoveredDropID: String? = nil
    @State private var expandedFolderIDs: Set<String> = Set(UserDefaults.standard.stringArray(forKey: "lastExpandedFolderIDs") ?? [])

    @ViewBuilder private var baseMainView: some View {
        HStack(spacing: 0) {
            if columnVisibility != .detailOnly {
                Group {
                    if inspectorSide == "left" {
                        leftApertureInspector
                    } else {
                        sidebarView
                    }
                }
                // Fixed on BOTH axes. With only `.frame(width:)` SwiftUI still lets the content
                // negotiate its ideal width on every state change, so each slider render re-measured
                // the inspector and the canvas/divider shifted — the content "flapping" between wide
                // and narrow. A rigid frame ends the negotiation.
                .frame(
                    minWidth: CGFloat(leftInspectorWidth),
                    idealWidth: CGFloat(leftInspectorWidth),
                    maxWidth: CGFloat(leftInspectorWidth),
                    alignment: .topLeading
                )
                .clipped()
                .layoutPriority(1)
                .background(Color(red: 0.13, green: 0.14, blue: 0.16))

                Rectangle()
                    .fill(Color.primary.opacity(0.14))
                    .frame(width: 8)
                    .onHover { inside in
                        // set() instead of push()/pop(): a stack that is popped on an event that never
                        // arrives leaves the resize cursor stuck, which made the whole GUI feel broken.
                        if inside { NSCursor.resizeLeftRight.set() } else { NSCursor.arrow.set() }
                    }
                    .gesture(
                        DragGesture(minimumDistance: 1, coordinateSpace: .global)
                            .onChanged { val in
                                let start = leftInspectorDragStartWidth ?? leftInspectorWidth
                                if leftInspectorDragStartWidth == nil { leftInspectorDragStartWidth = start }
                                let target = min(560, max(230, start + val.translation.width))
                                // Only relayout when the width actually changes by a meaningful amount.
                                if abs(target - leftInspectorWidth) >= 2 { leftInspectorWidth = target }
                            }
                            .onEnded { _ in leftInspectorDragStartWidth = nil }
                    )
            }
            HStack(spacing: 0) {
                VStack(spacing: 0) {
                    if isEditing {
                        Color.clear.frame(width: 0, height: 0).onAppear { if store.proxyCIImage == nil, let a = store.selectedAsset { store.selectAsset(a) } }
                        Group {
                            if let player = store.videoPlayer, store.selectedAsset?.mediaType == .video {
                                ApertureVideoPlayerView(player: player)
                            } else if let a = store.selectedAsset, a.mediaType == .video {
                                AssetVideoPlayerView(asset: a)
                            } else {
                                viewerCanvas
                            }
                        }.frame(maxWidth: .infinity, maxHeight: .infinity)
                        apertureCenterControlBar
                        if showFilmstrip { apertureFilmstripView }
                    } else {
                        gridAndMapView.frame(maxWidth: .infinity, maxHeight: .infinity)
                        if !["COLLECTIONS_HOME", "PEOPLE_ALL", "MEMORIES_ALL", "ALL_ALBUMS"].contains(store.selectedAlbumID) && !showMemorySlideshow {
                            apertureCenterControlBar
                        }
                    }
                    if isEditing || (!["COLLECTIONS_HOME", "PEOPLE_ALL", "MEMORIES_ALL", "ALL_ALBUMS"].contains(store.selectedAlbumID) && !showMemorySlideshow) {
                        apertureBottomStrip
                    }
                }
                .frame(minWidth: 0, maxWidth: .infinity, maxHeight: .infinity)
                .clipped()
                .layoutPriority(-1)

                if inspectorSide == "right" && showRightInspector {
                    Rectangle()
                        .fill(Color.primary.opacity(0.14))
                        .frame(width: 8)
                        .onHover { inside in
                            if inside { NSCursor.resizeLeftRight.set() } else { NSCursor.arrow.set() }
                        }
                        .gesture(
                            DragGesture(minimumDistance: 1, coordinateSpace: .global)
                                .onChanged { val in
                                    let start = inspectorDragStartWidth ?? rightInspectorWidth
                                    if inspectorDragStartWidth == nil { inspectorDragStartWidth = start }
                                    let target = min(560, max(250, start - val.translation.width))
                                    if abs(target - rightInspectorWidth) >= 2 { rightInspectorWidth = target }
                                }
                                .onEnded { _ in inspectorDragStartWidth = nil }
                        )
                    leftApertureInspector
                        .frame(
                            minWidth: CGFloat(rightInspectorWidth),
                            idealWidth: CGFloat(rightInspectorWidth),
                            maxWidth: CGFloat(rightInspectorWidth),
                            alignment: .topLeading
                        )
                        .clipped()
                        .layoutPriority(1)
                        .background(Color(red: 0.13, green: 0.14, blue: 0.16))
                        .transition(.move(edge: .trailing))
                }
            }
        }
        .modifier(PhotoCommanderToolbarModifier(
            store: store, searchQuery: $searchQuery, targetParentFolderID: $targetParentFolderID,
            newItemTitle: $newItemTitle, createSheetMode: $createSheetMode, showLibraryDoctor: $showLibraryDoctor,
            showLightTableSheet: $showLightTableSheet, showBookStudioSheet: $showBookStudioSheet,
            showSlideshowStudioSheet: $showSlideshowStudioSheet, showWebJournalSheet: $showWebJournalSheet,
            showExportPresetsSheet: $showExportPresetsSheet, isEditing: $isEditing, inspectorTab: $inspectorTab, activeTab: $activeTab,
            showRightInspector: $showRightInspector, showApertureLoupe: $showApertureLoupe,
            isLoupeZoom: $isLoupeZoom, showSpiritLevel: $showSpiritLevel, showFilmstrip: $showFilmstrip,
            showKeywordManager: $showKeywordManager, showProToolsSheet: $showProToolsSheet,
            showHUD: $showHUD, appearanceMode: $appearanceMode, isFullScreen: $isFullScreen,
            splitCompare: $splitCompare, showBefore: $showBefore,
            toggleFullScreen: toggleFullScreen
        ))
    }

    var body: some View {
        applyOverlaysAndHandlers(applySheets(applyFeatureSheets(baseMainView)))
    }

    @ViewBuilder private func applyFeatureSheets<V: View>(_ v: V) -> some View {
        v
        .sheet(isPresented: $showProToolsSheet) { ProToolsSheetView(store: store, isPresented: $showProToolsSheet) }
        .sheet(isPresented: $showLibraryDoctor) {
            ApertureLibraryDoctorView()
                .environmentObject(store)
                .frame(minWidth: 680, minHeight: 520)
        }
        .sheet(isPresented: $showLightTableSheet) {
            ApertureLightTableView(
                store: store,
                availableAssets: activeProjectAssets,
                onEditAsset: { asset in
                    showLightTableSheet = false
                    store.selectAsset(asset)
                    isEditing = true
                },
                onPlaySlideshow: { assets in
                    if !assets.isEmpty {
                        store.selectedAssetIDs = Set(assets.map(\.localIdentifier))
                    }
                    showLightTableSheet = false
                    showSlideshowStudioSheet = true
                },
                onClose: { showLightTableSheet = false }
            )
            .frame(minWidth: 1050, minHeight: 720)
        }
        .sheet(isPresented: $showBookStudioSheet) {
            ApertureBookStudioView(
                store: store,
                assets: activeProjectAssets,
                initialTitle: "Photo Commander Photo Book",
                onClose: { showBookStudioSheet = false }
            )
            .frame(minWidth: 1050, minHeight: 720)
        }
        .sheet(isPresented: $showSlideshowStudioSheet) {
            ApertureSlideshowStudioView(
                store: store,
                slides: activeProjectAssets,
                showTitle: "Photo Commander Slideshow",
                onClose: { showSlideshowStudioSheet = false }
            )
            .frame(minWidth: 1050, minHeight: 720)
        }
        .sheet(isPresented: $showWebJournalSheet) {
            ApertureWebJournalSheet(
                store: store,
                assets: activeProjectAssets,
                initialTitle: "Web Journal",
                onClose: { showWebJournalSheet = false }
            )
            .frame(minWidth: 960, minHeight: 680)
        }
        .sheet(isPresented: $showExportPresetsSheet) {
            ApertureExportPresetsSheet(
                store: store,
                assets: activeProjectAssets,
                onClose: { showExportPresetsSheet = false }
            )
            .frame(minWidth: 880, minHeight: 620)
        }
        .overlay {
            if showSurveyMode {
                SurveyModeOverlayView(store: store, isPresented: $showSurveyMode)
            }
            if isFullScreen {
                ZStack(alignment: .topTrailing) {
                    Color.black.ignoresSafeArea(); viewerCanvas
                    if showHUD { AdjustmentsInspectorView(store: store).frame(width: 280).background(.ultraThinMaterial).cornerRadius(10).padding(16) }
                    HStack(spacing: 8) {
                        Button(showHUD ? "Hide HUD (I)" : "Show HUD (I)") { showHUD.toggle() }.keyboardShortcut("i", modifiers: []).controlSize(.small)
                        Button("Exit Full Screen (F)") { toggleFullScreen() }.buttonStyle(.borderedProminent).tint(.orange).controlSize(.small)
                    }.padding(16).frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .bottomLeading)
                }
            }
        }
    }

    @ViewBuilder private func applySheets<V: View>(_ v: V) -> some View {
        v
        .sheet(item: Binding(
            get: { renameTargetID.map { RenameItem(id: $0) } },
            set: { if $0 == nil { renameTargetID = nil } }
        )) { item in
            VStack(alignment: .leading, spacing: 14) {
                Text("Rename Item").font(.headline)
                TextField("New name", text: $renameText)
                    .textFieldStyle(.roundedBorder)
                    .onSubmit {
                        store.renameCollection(id: item.id, newTitle: renameText)
                        renameTargetID = nil
                    }
                HStack {
                    Spacer()
                    Button("Cancel") { renameTargetID = nil }
                    Button("Save Name") {
                        store.renameCollection(id: item.id, newTitle: renameText)
                        renameTargetID = nil
                    }
                    .buttonStyle(.borderedProminent).tint(.orange)
                    .disabled(renameText.trimmingCharacters(in: .whitespaces).isEmpty)
                }
            }
            .padding(20)
            .frame(width: 340)
        }
        .alert(item: $deleteTarget) { target in
            Alert(
                title: Text("Delete \"\(target.title)\"?"),
                message: Text(target.isFolder
                    ? "This removes the folder from your Photo Library. Your photos stay safely in All Photos."
                    : "This removes the album. Your photos stay safely in All Photos."),
                primaryButton: .destructive(Text("Delete")) {
                    store.deleteCollection(id: target.id)
                },
                secondaryButton: .cancel()
            )
        }
        .sheet(isPresented: Binding(get: { createSheetMode != 0 }, set: { if !$0 { createSheetMode = 0; editingSmartID = nil } })) {
            if createSheetMode == 3 || createSheetMode == 4 { smartAlbumSheetView } else { createItemSheetView }
        }
    }

    @ViewBuilder private func applyOverlaysAndHandlers<V: View>(_ v: V) -> some View {
        v
        .onChange(of: store.assets.count) { oldCount, newCount in
            let sidecarDir = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask).first!.appendingPathComponent("PhotoCommander/sidecars")
            smartSearch.startFullLibraryIndexing(sidecarDir: sidecarDir)
            // Only re-filter when the library actually changed size. This used to run on every
            // change, which meant a full pass over 47,863 assets and a jump back to the first
            // row of the grid each time. A no-op change must not move the user's view.
            guard oldCount != newCount else { return }
            store.refreshFilteredGridAssets(ratingFilter: minRatingFilter)
            if newCount < gridWindowStart { gridWindowStart = 0 }
        }
        .onChange(of: searchQuery) { _, newVal in handleSearchQueryChange(newVal) }
        .onChange(of: minRatingFilter) { _, newVal in store.refreshFilteredGridAssets(ratingFilter: newVal) }
        .onChange(of: store.photoStacks.count) { _, _ in store.refreshFilteredGridAssets(ratingFilter: minRatingFilter) }
        .preferredColorScheme(appearanceMode == 1 ? .dark : (appearanceMode == 2 ? .light : nil))
        .onAppear { setupOnAppear() }
        .onChange(of: appearanceMode) { _, mode in
            NSApp.appearance = mode == 1 ? NSAppearance(named: .darkAqua) : (mode == 2 ? NSAppearance(named: .aqua) : nil)
        }
        .overlay { statusOverlaysView }
        .onReceive(NotificationCenter.default.publisher(for: NSNotification.Name("MenuAction"))) { note in
            if let cmd = note.object as? String { handleMenuAction(cmd) }
        }
        .onAppear { installMonitors() }
    }


    private func installMonitors() {
            guard !didInstallMonitors else { return }
            didInstallMonitors = true
            store.requestAccess()
            NSEvent.addLocalMonitorForEvents(matching: .keyDown) { ev in
                if NSApp.keyWindow?.firstResponder is NSTextView { return ev }
                let flags = ev.modifierFlags.intersection(.deviceIndependentFlagsMask)
                let ch = ev.charactersIgnoringModifiers?.lowercased() ?? ""
                if flags == .command && ch == "a" { store.selectAllAssets(); return nil }
                if flags == .command && ch == "k" { showKeywordManager.toggle(); return nil }
                if flags == .command && ch == "f" { NotificationCenter.default.post(name: NSNotification.Name("FocusSearchField"), object: nil); return nil }
                if flags == .command && ch == "i" { withAnimation(.easeInOut(duration: 0.16)) { if inspectorSide == "right" { showRightInspector.toggle() } else { columnVisibility = (columnVisibility == .detailOnly ? .all : .detailOnly) } }; return nil }
                if flags == .command && ch == "1" {
                    if inspectorSide == "right" { showRightInspector = true } else { columnVisibility = .all }
                    leftInspectorTab = 0; return nil
                }
                if flags == .command && ch == "2" {
                    if inspectorSide == "right" { showRightInspector = true } else { columnVisibility = .all }
                    leftInspectorTab = 1; inspectorTab = .metadata; return nil
                }
                if flags == .command && ch == "3" {
                    if inspectorSide == "right" { showRightInspector = true } else { columnVisibility = .all }
                    leftInspectorTab = 2; inspectorTab = .adjustments; return nil
                }
                if flags == [.command, .shift] && ch == "a" { store.deselectAllAssets(); return nil }
                if NSApp.keyWindow?.firstResponder is NSTextField { return ev }
                if flags.isEmpty && ev.keyCode == 53 {
                    if store.activeCanvasPicker != .none || store.activeBrushTool > 0 || showApertureLoupe || isLoupeZoom || showSpiritLevel {
                        store.activeCanvasPicker = .none; store.activeBrushTool = 0; showApertureLoupe = false; isLoupeZoom = false; showSpiritLevel = false
                        return nil
                    }
                    if isEditing { isEditing = false; activeTab = 0; return nil }
                    if store.effectiveSelectedCount > 1 || store.isAllSelected { store.clearSelection(); return nil }
                }
                if flags.isEmpty && (ev.keyCode == 36 || ev.keyCode == 49) {
                    if isEditing { isEditing = false; activeTab = 0 }
                    else if store.selectedAsset != nil { isEditing = true; showRightInspector = true; inspectorTab = .adjustments; activeTab = 0 }
                    return nil
                }
                if flags.isEmpty && (ev.keyCode == 51 || ev.keyCode == 117) { store.deleteSelectedAssets(); return nil }
                if flags.isEmpty {
                    switch ch {
                    case "g": activeTab = 0; isEditing = false; return nil
                    case "v": activeTab = 1; return nil
                    case "e": if store.selectedAsset != nil { isEditing.toggle(); return nil }
                    case "w": if store.selectedAsset != nil || isEditing { isEditing = true; store.activeBrushTool = 0; store.activeCanvasPicker = .none; store.isPickingWhiteBalance.toggle(); return nil }
                    case "z": isLoupeZoom.toggle(); return nil
                    case "l", "`": showApertureLoupe.toggle(); return nil
                    case "h": showHUD.toggle(); return nil
                    case "o": if store.selectedAsset != nil || isEditing { isEditing = true; showRightInspector = true; inspectorTab = .adjustments; store.activeBrushTool = (store.activeBrushTool == 2 && store.selectedBrushEffect == .dodge) ? 0 : 2; if store.activeBrushTool == 2 { store.selectedBrushEffect = .dodge }; return nil }
                    case "m": if !store.recipe.aiMasks.isEmpty { if store.selectedMaskID == nil { store.selectedMaskID = store.recipe.aiMasks.first?.id }; store.showMaskOverlay.toggle(); store.renderPreview() }; return nil
                    case "f": toggleFullScreen(); return nil
                    case "p": if store.selectedAsset != nil { store.cullPickAndAdvance() }; return nil
                    case "x": if store.selectedAsset != nil { store.cullRejectAndAdvance() }; return nil
                    default: break
                    }
                }
                if flags == .shift && ch == "o" {
                    if store.selectedAsset != nil || isEditing { isEditing = true; showRightInspector = true; inspectorTab = .adjustments; store.activeBrushTool = (store.activeBrushTool == 2 && store.selectedBrushEffect == .burn) ? 0 : 2; if store.activeBrushTool == 2 { store.selectedBrushEffect = .burn }; return nil }
                }
                return ev
            }
            if let saved = UserDefaults.standard.string(forKey: "lastSelectedAlbumID"), !saved.isEmpty {
                store.selectedAlbumID = saved
            }
            if showWelcomeOnLaunch { showWelcome = true }
            NotificationCenter.default.addObserver(forName: NSNotification.Name("ShowWelcome"), object: nil, queue: .main) { _ in showWelcome = true }
            NotificationCenter.default.addObserver(forName: NSNotification.Name("CreateItem"), object: nil, queue: .main) { note in
                let mode = note.object as? Int
                Task { @MainActor in
                    if let mode {
                        targetParentFolderID = store.isFolderID(store.selectedAlbumID) ? store.selectedAlbumID : nil
                        newItemTitle = ""
                        createSheetMode = mode
                    }
                }
            }
            }

    private func handleSearchQueryChange(_ newVal: String) {
        searchDebounceTask?.cancel()
        let clean = newVal.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        if clean.isEmpty { debouncedSearchTokens = []; store.refreshFilteredGridAssets(tokens: [], ratingFilter: minRatingFilter) } else {
            searchDebounceTask = Task {
                try? await Task.sleep(nanoseconds: 180_000_000)
                guard !Task.isCancelled else { return }
                debouncedSearchTokens = clean.split(whereSeparator: { $0.isWhitespace }).map(String.init)
                // Run the smart index first: the grid filter reads its result snapshot, and without
                // this the search box only ever matched locally stored keywords.
                smartSearch.runSearch(query: clean, fallbackAssets: store.assets)
                try? await Task.sleep(nanoseconds: 120_000_000)
                store.refreshFilteredGridAssets(tokens: debouncedSearchTokens, ratingFilter: minRatingFilter)
            }
        }
    }

    private func setupOnAppear() {
            NSApp.appearance = appearanceMode == 1 ? NSAppearance(named: .darkAqua) : (appearanceMode == 2 ? NSAppearance(named: .aqua) : nil)
    }



    private func handleMenuAction(_ cmd: String) {
            switch cmd {
            case "tab0": activeTab = 0; isEditing = false
            case "exitEdit": isEditing = false; activeTab = 0
            case "tab1": activeTab = 1
            case "toggleBefore": showBefore.toggle(); if showBefore { splitCompare = false }
            case "toggleSplit": splitCompare.toggle(); if splitCompare { showBefore = false }
            case "toggleLoupe": isLoupeZoom.toggle()
            case "apertureLoupe": showApertureLoupe.toggle()
            case "toggleHUD": showHUD.toggle()
            case "toggleFS": toggleFullScreen()
            case "prevPhoto": if store.selectedAsset?.mediaType == .video && isEditing { store.stepVideoFrame(by: -1) } else { stepPhoto(-1); gridWindowFits(assetID: store.selectedAsset?.localIdentifier ?? "") }
            case "nextPhoto": if store.selectedAsset?.mediaType == .video && isEditing { store.stepVideoFrame(by: 1) } else { stepPhoto(1); gridWindowFits(assetID: store.selectedAsset?.localIdentifier ?? "") }
            case "saveNow": store.saveToApplePhotos()
            case "editView": if store.selectedAsset != nil { isEditing.toggle() }
            case "renameSelected": if let a = store.selectedAsset { photoRenameText = store.customDisplayName(for: a); showPhotoRenameSheet = true }
            case "dodgeTool": if store.selectedAsset != nil || isEditing { isEditing = true; showRightInspector = true; inspectorTab = .adjustments; store.activeBrushTool = (store.activeBrushTool == 2 && store.selectedBrushEffect == .dodge) ? 0 : 2; if store.activeBrushTool == 2 { store.selectedBrushEffect = .dodge } }
            case "burnTool": if store.selectedAsset != nil || isEditing { isEditing = true; showRightInspector = true; inspectorTab = .adjustments; store.activeBrushTool = (store.activeBrushTool == 2 && store.selectedBrushEffect == .burn) ? 0 : 2; if store.activeBrushTool == 2 { store.selectedBrushEffect = .burn } }
            case "showShortcuts": showShortcutsSheet.toggle()
            case "showLicenses": showLicensesSheet.toggle()
            case "keywordManager": showKeywordManager.toggle()
            case "dupVersion": store.duplicateCurrentVersion()
            case "newVersionMaster": store.createNewVersionFromMaster()
            case "deleteVersion": if let vid = store.currentVersionID { store.deleteVersion(vid) }
            case "visualLookUp": store.performVisualLookUp()
            case "flipHorizontal": if store.selectedAsset != nil { store.flipHorizontal() }
            case "importLUT": store.importCubeLUTFromPanel()
            case "exportFormatted": store.showExportDialog()
            case "mergeHDR": showHDRMergeSheet = true
            case "selectAll": store.selectAllAssets()
            case "deselectAll": store.deselectAllAssets()
            default: break
            }
    }


    @ViewBuilder private var statusOverlaysView: some View {
        ZStack {
            if showShortcutsSheet { KeyboardShortcutsHUDView(isPresented: $showShortcutsSheet) }
            if showTrashAuthSheet { trashAuthOverlay }
            if showHUD && !isFullScreen {
                ApertureHUDView(store: store, isPresented: $showHUD)
                    .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topTrailing)
                    .padding(20)
            }
            if showWelcome { WelcomeHUDView(store: store, isPresented: $showWelcome, onOpenLatestRAW: { if store.selectedAsset != nil { isEditing = true; showRightInspector = true; inspectorTab = .adjustments } }, onOpenMap: { activeTab = 1 }) }
            if store.isStitching {
                ZStack {
                    Color.black.opacity(0.45).ignoresSafeArea()
                    HStack(spacing: 12) {
                        ProgressView().controlSize(.small)
                        Text(store.statusText).font(.headline).foregroundColor(.white)
                    }.padding(20).background(.ultraThinMaterial, in: RoundedRectangle(cornerRadius: 14))
                }
            }
            if let prog = store.rawForgeProgress {
                ZStack {
                    Color.black.opacity(0.45).ignoresSafeArea()
                    VStack(spacing: 10) {
                        HStack(spacing: 10) {
                            ProgressView().controlSize(.small)
                            Text(store.rawForgeLabel).font(.headline.monospacedDigit()).foregroundColor(.white)
                            Spacer()
                            Text("\(Int((prog * 100).rounded()))%").font(.headline.monospacedDigit()).foregroundColor(.orange)
                        }
                        ProgressView(value: prog, total: 1.0).progressViewStyle(.linear).tint(.orange)
                        HStack {
                            Spacer()
                            Button("Cancel") { store.cancelActiveExternalProcess() }
                                .buttonStyle(.borderedProminent)
                                .tint(.red)
                                .controlSize(.small)
                                .keyboardShortcut(.cancelAction)
                        }
                    }
                    .padding(20).frame(width: 420)
                    .background(.ultraThinMaterial, in: RoundedRectangle(cornerRadius: 14))
                    .overlay(RoundedRectangle(cornerRadius: 14).stroke(Color.orange, lineWidth: 1.5))
                    .shadow(radius: 20)
                }
            }
                }
    }


    @ViewBuilder private var smartAlbumSheetView: some View {
        ApplePhotosSmartAlbumSheet(store: store,
                                   editingID: createSheetMode == 4 ? editingSmartID : nil,
                                   parentFolderID: targetParentFolderID,
                                   onClose: { createSheetMode = 0; editingSmartID = nil })
    }

    @ViewBuilder private var createItemSheetView: some View {
            VStack(alignment: .leading, spacing: 14) {
                Text(createSheetMode == 2 ? "New Album" : "New Folder").font(.headline)
                TextField("Name...", text: $newItemTitle).textFieldStyle(.roundedBorder)
                HStack {
                    Button("Cancel") { createSheetMode = 0 }; Spacer()
                    Button("Create") {
                        if let pid = targetParentFolderID { expandedFolderIDs.insert(pid) }
                        if createSheetMode == 1 { store.createApplePhotosFolder(title: newItemTitle, parentFolderID: targetParentFolderID) }
                        else if createSheetMode == 2 { store.createApplePhotosAlbum(title: newItemTitle, parentFolderID: targetParentFolderID, addSelected: true) }
                        createSheetMode = 0
                    }.buttonStyle(.borderedProminent).tint(.orange)
                     .disabled(newItemTitle.trimmingCharacters(in: .whitespaces).isEmpty)
                }
            }.padding(20).frame(width: 470)
            }

    struct FolderTabTipShape: Shape {
        func path(in r: CGRect) -> Path {
            var p = Path()
            let slant: CGFloat = 6, rad: CGFloat = 4
            p.move(to: CGPoint(x: 0, y: r.maxY))
            p.addLine(to: CGPoint(x: slant, y: r.minY + rad))
            p.addQuadCurve(to: CGPoint(x: slant + rad, y: r.minY), control: CGPoint(x: slant, y: r.minY))
            p.addLine(to: CGPoint(x: r.maxX - slant - rad, y: r.minY))
            p.addQuadCurve(to: CGPoint(x: r.maxX - slant, y: r.minY + rad), control: CGPoint(x: r.maxX - slant, y: r.minY))
            p.addLine(to: CGPoint(x: r.maxX, y: r.maxY))
            p.closeSubpath()
            return p
        }
    }

    func inspectorTabButton(_ tab: InspectorTab) -> some View {
        let sel = (inspectorTab == tab)
        return Button(action: {
            inspectorTab = tab
            if tab == .adjustments && store.selectedAsset != nil { isEditing = true }
            else if tab == .maps { isEditing = false; activeTab = 1 }
        }) {
            HStack(spacing: 4) {
                Image(systemName: tab.icon).font(.system(size: 10, weight: .semibold))
                Text(tab.title).font(.system(size: 10.5, weight: sel ? .semibold : .medium))
                    .lineLimit(1)
            }
            .foregroundColor(sel ? .white : .white.opacity(0.65))
            .frame(maxWidth: .infinity)
            .padding(.top, sel ? 7 : 6)
            .padding(.bottom, sel ? 6 : 5)
            .padding(.horizontal, 6)
            .background(
                FolderTabTipShape()
                    .fill(sel ? Color(white: 0.17) : Color(white: 0.12))
                    .overlay(FolderTabTipShape().stroke(sel ? Color.orange.opacity(0.85) : Color.white.opacity(0.12), lineWidth: sel ? 1.2 : 0.8))
            )
            .offset(y: sel ? 1 : 2)
        }
        .buttonStyle(.plain)
        .zIndex(sel ? 1 : 0)
        .keyboardShortcut(KeyEquivalent(Character("\(tab.rawValue + 1)")), modifiers: .control)
    }


    // Superseded: every button that lived here now sits in the single top toolbar
    // (PhotoCommanderToolbar.swift). Kept as a no-op so nothing else can call it by mistake.
    @ViewBuilder var editTopToolBar: some View {
        EmptyView()
    }

    var editTopToolBarLegacy: some View {
        HStack(spacing: 8) {
            Spacer(minLength: 0)
            Button(action: { store.autoEnhance() }) { Image(systemName: "wand.and.stars") }.help("Auto Enhance (⌘U)")
            Button(action: { store.runRawForgeDenoise() }) { Image(systemName: "sparkles") }.help("AI RAW Denoise (⇧⌘D)")
            Divider().frame(height: 14)
            Button(action: { splitCompare.toggle(); if splitCompare { showBefore = false } }) { Image(systemName: "square.split.2x1").foregroundColor(splitCompare ? .orange : .primary) }.help("Split View (\\)")
            Button(action: { showBefore.toggle(); if showBefore { splitCompare = false } }) { Image(systemName: "rectangle.on.rectangle").foregroundColor(showBefore ? .orange : .primary) }.help("Before/After (M)")
            Button(action: { showApertureLoupe.toggle() }) { Image(systemName: "loupe").foregroundColor(showApertureLoupe ? .orange : .primary) }.help("Loupe (L)")
            Button(action: { isLoupeZoom.toggle() }) { Image(systemName: "plus.magnifyingglass").foregroundColor(isLoupeZoom ? .orange : .primary) }.help("100% Zoom (Z)")
            Divider().frame(height: 14)
            Button(action: { store.activeBrushTool = 0; store.activeCanvasPicker = .none; store.isPickingWhiteBalance.toggle() }) { Image(systemName: "eyedropper.halffull").foregroundColor(store.isPickingWhiteBalance ? .orange : .primary) }.help("White Balance (W)")
            Button(action: { store.isPickingWhiteBalance = false; store.activeCanvasPicker = .none; if store.selectedBrushEffect == .dodge || store.selectedBrushEffect == .burn || store.selectedBrushEffect == .cleanUp { store.selectedBrushEffect = BrushEffect.allCases.first ?? store.selectedBrushEffect }; store.activeBrushTool = (store.activeBrushTool == 2 ? 0 : 2); leftInspectorTab = 2 }) { Image(systemName: "paintbrush").foregroundColor(store.activeBrushTool == 2 && store.selectedBrushEffect != .dodge && store.selectedBrushEffect != .burn && store.selectedBrushEffect != .cleanUp ? .orange : .primary) }.help("Brush")
            Button(action: { store.isPickingWhiteBalance = false; store.activeCanvasPicker = .none; store.activeBrushTool = (store.activeBrushTool == 1 ? 0 : 1); leftInspectorTab = 2 }) { Image(systemName: "bandage").foregroundColor(store.activeBrushTool == 1 ? .orange : .primary) }.help("Heal")
            Button(action: { store.isPickingWhiteBalance = false; store.activeCanvasPicker = .none; if store.activeBrushTool == 2 && store.selectedBrushEffect == .dodge { store.activeBrushTool = 0 } else { store.selectedBrushEffect = .dodge; store.activeBrushTool = 2; leftInspectorTab = 2 } }) { Image(systemName: "sun.max.fill").foregroundColor(store.activeBrushTool == 2 && store.selectedBrushEffect == .dodge ? .orange : .primary) }.help("Dodge")
            Button(action: { store.isPickingWhiteBalance = false; store.activeCanvasPicker = .none; if store.activeBrushTool == 2 && store.selectedBrushEffect == .burn { store.activeBrushTool = 0 } else { store.selectedBrushEffect = .burn; store.activeBrushTool = 2; leftInspectorTab = 2 } }) { Image(systemName: "moon.fill").foregroundColor(store.activeBrushTool == 2 && store.selectedBrushEffect == .burn ? .orange : .primary) }.help("Burn")
            Button(action: { store.isPickingWhiteBalance = false; store.activeCanvasPicker = .none; if store.activeBrushTool == 2 && store.selectedBrushEffect == .cleanUp { store.activeBrushTool = 0 } else { store.selectedBrushEffect = .cleanUp; store.activeBrushTool = 2; leftInspectorTab = 2; if store.brushRadius < 0.035 { store.brushRadius = 0.045 } } }) { Image(systemName: "eraser").foregroundColor(store.activeBrushTool == 2 && store.selectedBrushEffect == .cleanUp ? .orange : .primary) }.help("Clean Up")
            Button(action: { store.addAIMask(type: .subject); leftInspectorTab = 2 }) { Image(systemName: "person.crop.rectangle") }.help("AI Mask")
            Divider().frame(height: 14)
            Button(action: { if let a = store.selectedAsset { store.liftFromAsset(a) } }) { Image(systemName: "eyedropper") }.help("Lift")
            Button(action: { store.stampToSelectedAssets() }) { Image(systemName: "paintbrush.pointed") }.disabled(store.liftedRecipe == nil).help("Stamp")
            Button(action: { showFilmstrip.toggle() }) { Image(systemName: "rectangle.split.1x2").foregroundColor(showFilmstrip ? .orange : .primary) }.help("Filmstrip")
            Button(action: { store.rotate90CCW() }) { Image(systemName: "rotate.left") }.help("Rotate Left (⌘R)")
            Button(action: { store.rotate90CW() }) { Image(systemName: "rotate.right") }.help("Rotate Right (⌥⌘R)")
            Button(action: { store.autoStraightenHorizon(); NotificationCenter.default.post(name: NSNotification.Name("StraightenGridPulse"), object: false) }) { Image(systemName: "level") }.help("Auto Horizon (⌥⌘L)")
            Button(action: { store.copyLiveTextFromSelected() }) { Image(systemName: "text.viewfinder") }.help("Copy Text (⇧⌘T)")
            Button(action: { NotificationCenter.default.post(name: NSNotification.Name("MenuAction"), object: "keywordManager") }) { Image(systemName: "tag") }.help("Keywords")
            Button(action: { NotificationCenter.default.post(name: NSNotification.Name("MenuAction"), object: "exportFormatted") }) { Image(systemName: "square.and.arrow.up") }.help("Export (⌘E)")
            Divider().frame(height: 14)
            Menu {
                Button("Original / Reset") { store.applyAspectCrop(ratio: nil) }
                Button("Square (1:1)") { store.applyAspectCrop(ratio: 1.0) }
                Button("16:9 Widescreen") { store.applyAspectCrop(ratio: 16.0 / 9.0) }
                Button("4:3 Standard") { store.applyAspectCrop(ratio: 4.0 / 3.0) }
                Button("3:2 (35mm)") { store.applyAspectCrop(ratio: 3.0 / 2.0) }
            } label: {
                Image(systemName: "aspectratio")
            }
            .menuStyle(.borderlessButton)
            .fixedSize()
            .help("Aspect Ratio")
            Spacer(minLength: 0)
        }
        .buttonStyle(.plain)
        .font(.system(size: 13))
        .padding(.horizontal, 12).padding(.vertical, 6)
        .background(Color.black.opacity(0.35))
    }

    var leftApertureInspector: some View {
        VStack(spacing: 0) {
            HStack(spacing: 6) {
                HStack(spacing: 2) {
                    ForEach(showTetherTab ? [(0, "Projects", "folder.fill"), (1, "Info", "info.circle.fill"), (2, "Adjustments", "slider.horizontal.3"), (3, "Tether", "camera.shutter.button")] : [(0, "Projects", "folder.fill"), (1, "Info", "info.circle.fill"), (2, "Adjustments", "slider.horizontal.3")], id: \.0) { idx, lbl, ico in
                        let active = (leftInspectorTab == idx)
                        Button(action: { withAnimation(.easeOut(duration: 0.14)) { leftInspectorTab = idx } }) {
                            HStack(spacing: 4) {
                                Image(systemName: ico)
                                    .font(.system(size: 10, weight: .semibold))
                                    .foregroundColor(active ? .orange : Color.white.opacity(0.55))
                                Text(lbl)
                                    .font(.system(size: 11, weight: active ? .semibold : .medium))
                                    .foregroundColor(active ? .white : Color.white.opacity(0.68))
                                    .lineLimit(1)
                                    .minimumScaleFactor(0.85)
                            }
                            .frame(maxWidth: .infinity, minHeight: 24, maxHeight: 24)
                            .background(
                                ZStack(alignment: .bottom) {
                                    RoundedRectangle(cornerRadius: 5, style: .continuous)
                                        .fill(active ? Color(white: 0.24) : Color.clear)
                                    if active {
                                        RoundedRectangle(cornerRadius: 5, style: .continuous)
                                            .stroke(Color.white.opacity(0.14), lineWidth: 0.8)
                                        Capsule()
                                            .fill(Color.orange)
                                            .frame(width: 24, height: 2)
                                            .padding(.bottom, 1.5)
                                    }
                                }
                            )
                            .contentShape(Rectangle())
                        }
                        .buttonStyle(.plain)
                    }
                }
                .padding(2.5)
                .background(Color.black.opacity(0.38), in: RoundedRectangle(cornerRadius: 7, style: .continuous))
                .overlay(RoundedRectangle(cornerRadius: 7, style: .continuous).stroke(Color.white.opacity(0.08), lineWidth: 0.8))
                .frame(maxWidth: .infinity)
                .contextMenu {
                    Toggle("Show Tether Tab in Sidebar", isOn: $showTetherTab)
                }
                Button(action: { showLibraryDoctor = true }) {
                    Image(systemName: "stethoscope")
                        .font(.system(size: 11.5, weight: .semibold))
                        .foregroundColor(.orange)
                        .frame(width: 24, height: 24)
                        .background(Color.white.opacity(0.06), in: RoundedRectangle(cornerRadius: 6, style: .continuous))
                }
                .buttonStyle(.plain)
                .help("Library Health & Preview Rebuild")
                Button(action: { inspectorSide = (inspectorSide == "left" ? "right" : "left") }) {
                    Image(systemName: "arrow.left.arrow.right")
                        .font(.system(size: 10.5, weight: .medium))
                        .foregroundColor(Color.white.opacity(0.75))
                        .frame(width: 24, height: 24)
                        .background(Color.white.opacity(0.06), in: RoundedRectangle(cornerRadius: 6, style: .continuous))
                }
                .buttonStyle(.plain)
                .help("Move Inspector Left/Right")
            }
            .padding(.horizontal, 10)
            .padding(.top, 8)
            .padding(.bottom, 6)
            Divider().opacity(0.15)
            if leftInspectorTab == 0 {
                sidebarView
            } else if leftInspectorTab == 1 {
                MetadataInspectorView(store: store) { isEditing = false; activeTab = 1 }
            } else if leftInspectorTab == 2 {
                AdjustmentsInspectorView(store: store)
            } else if showTetherTab {
                TetheredCaptureInspectorView(store: store)
            } else {
                sidebarView
            }
        }
        .frame(minWidth: 0, maxWidth: .infinity, maxHeight: .infinity)
        .clipped()
    }

    var rightInspectorView: some View {
        VStack(spacing: 0) {
            HStack(spacing: 6) {
                Picker("", selection: $inspectorTab) {
                    Label("Adjustments", systemImage: "slider.horizontal.3").tag(InspectorTab.adjustments)
                    Label("Info", systemImage: "info.circle").tag(InspectorTab.metadata)
                }
                .pickerStyle(.segmented)
                .labelsHidden()
                Button(action: { withAnimation(.easeInOut(duration: 0.16)) { showRightInspector = false } }) {
                    Image(systemName: "sidebar.right")
                        .font(.system(size: 12))
                        .foregroundColor(.secondary)
                }
                .buttonStyle(.plain)
                .help("Hide Inspector (⌘I)")
            }
            .padding(.horizontal, 10)
            .padding(.vertical, 8)
            .background(Color(white: 0.10))
            .overlay(Rectangle().fill(Color.white.opacity(0.12)).frame(height: 1), alignment: .bottom)

            if inspectorTab == .metadata {
                MetadataInspectorView(store: store) { isEditing = false; activeTab = 1 }
            } else {
                AdjustmentsInspectorView(store: store)
            }
        }
    }

    var sidebarView: some View {
        VStack(spacing: 0) {
            libraryTreeContent
        }
        .background(Color(red: 0.14, green: 0.15, blue: 0.17))
                .onChange(of: isEditing) { _, editing in
            withAnimation(.easeInOut(duration: 0.18)) {
                if editing {
                    leftInspectorTab = 2
                    if inspectorSide == "left" {
                        columnVisibility = .all
                    } else {
                        columnVisibility = .detailOnly
                        showRightInspector = true
                    }
                } else {
                    columnVisibility = .all
                    if inspectorSide == "left" { leftInspectorTab = 0 }
                }
            }
        }
        .onChange(of: store.selectedAlbumID) { _, newID in
            isEditing = false; searchQuery = ""; debouncedSearchTokens = []
            if newID == "RECENTLY_DELETED" {
                trashUnlocked = false; trashImages = []
                promptUnlockTrash()
            } else {
                trashUnlocked = false
                store.loadAssets()
            }
        }
        .onChange(of: expandedFolderIDs) { UserDefaults.standard.set(Array(expandedFolderIDs), forKey: "lastExpandedFolderIDs") }
    }

    var libraryTreeContent: some View {
            ScrollView {
                VStack(alignment: .leading, spacing: 2) {
                    Text("Library").font(.caption2.bold()).foregroundColor(.secondary).padding(.horizontal, 10).padding(.top, 8)
                    sidebarRow(id: "COLLECTIONS_HOME", title: "Collections", icon: "rectangle.stack", isFolder: false, depth: 0)
                    sidebarRow(id: "ALL_PHOTOS", title: "Library", icon: "photo.on.rectangle.angled", isFolder: false, depth: 0)
                    sidebarRow(id: "PEOPLE_ALL", title: "People & Pets", icon: "person.2", isFolder: false, depth: 0)
                    sidebarRow(id: "MEMORIES_ALL", title: "Memories", icon: "sparkles", isFolder: false, depth: 0)
                    sidebarRow(id: "RECENTLY_DELETED", title: "Recently Deleted", icon: "trash", isFolder: false, depth: 0)
                    ForEach(store.smartAlbums) { n in
                        sidebarRow(id: n.id, title: n.title, icon: n.icon, isFolder: false, depth: 0)
                    }

                    Divider().padding(.vertical, 6)
                    Button(action: { withAnimation(.easeInOut(duration: 0.15)) { expandMediaTypes.toggle() } }) {
                        HStack(spacing: 4) {
                            Image(systemName: expandMediaTypes ? "chevron.down" : "chevron.right").font(.system(size: 9, weight: .bold)).foregroundColor(.secondary)
                            Text("Media Types").font(.caption2.bold()).foregroundColor(.secondary)
                            Spacer()
                        }.padding(.horizontal, 10).contentShape(Rectangle())
                    }.buttonStyle(.plain)
                    if expandMediaTypes {
                        let mediaItems: [(String, String, String)] = [
                            ("MEDIA_VIDEO", "Videos", "video"),
                            ("MEDIA_SELFIES", "Selfies", "person.crop.square"),
                            ("MEDIA_LIVE", "Live Photos", "livephoto"),
                            ("MEDIA_PORTRAIT", "Portrait", "f.cursive.circle"),
                            ("MEDIA_PANO", "Panorama", "pano"),
                            ("MEDIA_SLO", "Slowmotion", "slowmo"),
                            ("MEDIA_SCREEN", "Screenshots", "camera.viewfinder"),
                            ("MEDIA_RAW", "RAW", "r.square")
                        ]
                        ForEach(mediaItems, id: \.0) { item in
                            let cnt = smartSearch.mediaTypeCounts[item.0] ?? 0
                            let isSel = (store.selectedAlbumID == item.0 && debouncedSearchTokens.isEmpty)
                            Button(action: { isEditing = false; activeTab = 0; searchQuery = ""; debouncedSearchTokens = []; store.selectedAlbumID = item.0 }) {
                                HStack(spacing: 8) {
                                    Image(systemName: item.2).font(.system(size: 12)).foregroundColor(.accentColor).frame(width: 16)
                                    Text(item.1).font(.system(size: 12, weight: isSel ? .semibold : .regular)).lineLimit(1)
                                    Spacer()
                                    if cnt > 0 { Text("\(cnt)").font(.system(size: 10.5).monospacedDigit()).foregroundColor(.secondary) }
                                }
                                .padding(.horizontal, 10).padding(.vertical, 4)
                                .background(isSel ? Color.white.opacity(0.16) : Color.clear, in: RoundedRectangle(cornerRadius: 8))
                                .foregroundColor(.primary)
                            }.buttonStyle(.plain).padding(.horizontal, 4)
                        }
                    }

                    Divider().padding(.vertical, 6)
                    Button(action: { withAnimation(.easeInOut(duration: 0.15)) { expandOthers.toggle() } }) {
                        HStack(spacing: 4) {
                            Image(systemName: expandOthers ? "chevron.down" : "chevron.right").font(.system(size: 9, weight: .bold)).foregroundColor(.secondary)
                            Text("Utilities").font(.caption2.bold()).foregroundColor(.secondary)
                            Spacer()
                        }.padding(.horizontal, 10).contentShape(Rectangle())
                    }.buttonStyle(.plain)
                    if expandOthers {
                        let otherItems: [(String, String, String, Bool)] = [
                            ("OTHER_FAV", "Favorites", "heart", false),
                            ("RECENTLY_DELETED", "Recently Deleted", "trash", true),
                            ("OTHER_DUPLICATES", "Duplicates", "square.on.square", false),
                            ("OTHER_TAKEN_BY_ME", "Taken by Me", "person.crop.rectangle", false),
                            ("OTHER_RECENT_SAVED", "Recently Saved", "square.and.arrow.down", false),
                            ("OTHER_VIEWED", "Recently Viewed", "eye", false),
                            ("OTHER_EDITED", "Recently Edited", "slider.horizontal.3", false),
                            ("OTHER_SHARED", "Recently Shared", "square.and.arrow.up", false),
                            ("OTHER_IMPORTED", "Imported", "square.and.arrow.down.on.square", false),
                            ("OTHER_MAP", "Map", "map", false)
                        ]
                        ForEach(otherItems, id: \.0) { item in
                            let cnt = smartSearch.otherCounts[item.0] ?? 0
                            let isSel = (item.0 == "OTHER_MAP") ? (activeTab == 1) : (store.selectedAlbumID == item.0 && debouncedSearchTokens.isEmpty)
                            Button(action: {
                                isEditing = false; searchQuery = ""; debouncedSearchTokens = []
                                if item.0 == "OTHER_MAP" { activeTab = 1 }
                                else {
                                    activeTab = 0
                                    store.selectedAlbumID = item.0
                                    if item.0 == "RECENTLY_DELETED" && !trashUnlocked { promptUnlockTrash() }
                                }
                            }) {
                                HStack(spacing: 8) {
                                    Image(systemName: item.2).font(.system(size: 12)).foregroundColor(.accentColor).frame(width: 16)
                                    Text(item.1).font(.system(size: 12, weight: isSel ? .semibold : .regular)).lineLimit(1)
                                    Spacer()
                                    if item.3 { Image(systemName: "lock.fill").font(.system(size: 9)).foregroundColor(.secondary) }
                                    if cnt > 0 { Text("\(cnt)").font(.system(size: 10.5).monospacedDigit()).foregroundColor(.secondary) }
                                }
                                .padding(.horizontal, 10).padding(.vertical, 4)
                                .background(isSel ? Color.white.opacity(0.16) : Color.clear, in: RoundedRectangle(cornerRadius: 8))
                                .foregroundColor(.primary)
                            }.buttonStyle(.plain).padding(.horizontal, 4)
                        }
                    }

                    Divider().padding(.vertical, 6)

                    HStack {
                        Text("Album").font(.caption2.bold()).foregroundColor(.secondary)
                            .onDrop(of: [.plainText, .utf8PlainText], isTargeted: nil) { providers in
                                handleDrop(providers, onto: "ROOT_FOLDERS")
                            }
                        Spacer()
                        Menu {
                            Picker("Sort Albums", selection: $store.albumSortMode) {
                                Text("Manual (Apple Photos)").tag(0)
                                Text("By Name (A–Z)").tag(1)
                                Text("By Newest First").tag(2)
                                Text("By Oldest First").tag(3)
                            }
                        } label: {
                            Image(systemName: "arrow.up.arrow.down.circle")
                                .foregroundColor(.orange)
                        }.buttonStyle(.plain).help("Sort Albums & Folders")

                        Menu {
                            Button("New Folder") { targetParentFolderID = nil; newItemTitle = ""; createSheetMode = 1 }
                            Button("New Album") { targetParentFolderID = nil; newItemTitle = ""; createSheetMode = 2 }
                            Button("New Smart Album") { newItemTitle = ""; smartRules = [SmartRule()]; smartMatchAll = true; createSheetMode = 3 }
                        } label: {
                            Image(systemName: "plus.circle.fill").foregroundColor(.orange)
                        }.buttonStyle(.plain)
                    }.padding(.horizontal, 10)

                    ForEach(visibleTreeRows) { n in
                        sidebarRow(id: n.id, title: n.title, icon: n.icon, isFolder: n.isFolder, depth: n.depth)
                    }
                }.padding(6)
            }
    }

    private func recomputeGridAssets() -> [PHAsset] {
        if debouncedSearchTokens.isEmpty && minRatingFilter == 0 && store.photoStacks.isEmpty { return store.assets }
        var hidden = Set<String>()
        for st in store.photoStacks where st.isCollapsed {
            for mid in st.memberIDs where mid != st.pickID { hidden.insert(mid) }
        }
        let baseList: [PHAsset]
        if debouncedSearchTokens.isEmpty && minRatingFilter == 0 && hidden.isEmpty {
            return store.assets
        }
        if !debouncedSearchTokens.isEmpty {
            let tl = debouncedSearchTokens.map { $0.lowercased() }
            let vm = Set(smartSearch.searchResults.map(\.localIdentifier))
            baseList = store.assets.filter { a in vm.contains(a.localIdentifier) || tl.allSatisfy { t in store.keywordsForAsset(a.localIdentifier).contains { $0.lowercased().contains(t) } } }
        } else {
            baseList = store.assets
        }
        let filtered = baseList.filter { a in
            if hidden.contains(a.localIdentifier) { return false }
            if minRatingFilter > 0 {
                let r = (store.selectedAsset?.localIdentifier == a.localIdentifier) ? store.recipe.rating : (store.assetRatingsCache[a.localIdentifier] ?? (a.isFavorite ? 5 : 0))
                if r < minRatingFilter { return false }
            }
            return true
        }
        return !debouncedSearchTokens.isEmpty && filtered.count > 400 ? Array(filtered.prefix(400)) : filtered
    }

    /// The grid used to recompute this from `store.assets` inside `body` (and `.onAppear`), so every
    /// 1px layout pass walked the whole library and rebuilt a multi-thousand element array. The
    /// result is now held in the model and only rebuilt when an input actually changes, and the grid
    /// shows a window of it that grows as you scroll.
    private var gridSource: [PHAsset] { store.filteredGridAssets.isEmpty ? store.assets : store.filteredGridAssets }

    private var displayedGridAssets: [PHAsset] {
        gridSlice(of: gridSource)
    }

    /// Integer bounds of the visible slice, so a cell does one comparison instead of building
    /// an identifier Set on every body pass.
    private var gridWindowBounds: (lo: Int, hi: Int) {
        let n = gridSource.count
        guard n > gridWindowSize else { return (0, n) }
        let cap = min(gridWindowSize, n)
        let start = min(max(0, gridWindowStart), n - cap)
        return (start, start + cap)
    }
    private var gridWindowLowerBound: Int { gridWindowBounds.lo }
    private var gridWindowUpperBound: Int { gridWindowBounds.hi }

    /// A window of at most `gridWindowSize` assets around `gridWindowStart`. Cells outside it are
    /// given to the grid as `EmptyView`s so a cell's position in the ForEach stays stable (that
    /// keeps selection indices and arrow-key stepping correct) while SwiftUI only has to
    /// reconcile the visible slice.
    private func gridSlice(of src: [PHAsset]) -> [PHAsset] {
        return src
    }

    /// Keep the window centred on the current photo, with a margin either side, and let it
    /// shrink back — a window that only grows is what made the grid slow down over time.
    private func gridWindowFits(assetID: String) {
        let src = gridSource
        guard src.count > gridWindowSize else {
            if gridWindowStart != 0 { gridWindowStart = 0 }
            return
        }
        guard let idx = src.firstIndex(where: { $0.localIdentifier == assetID }) else { return }
        let half = gridWindowSize / 2
        let lo = idx - half
        let hi = idx + half
        if lo < gridWindowStart || hi > gridWindowStart + gridWindowSize {
            let cap = min(gridWindowSize, src.count)
            gridWindowStart = min(max(0, lo), src.count - cap)
        }
    }

    @ViewBuilder var trashAuthOverlay: some View {
        ZStack {
            Color.black.opacity(0.6).ignoresSafeArea()
                .onTapGesture { showTrashAuthSheet = false }
            VStack(spacing: 14) {
                Image(systemName: "lock.fill").font(.system(size: 32)).foregroundColor(.orange)
                Text("Unlock Recently Deleted").font(.headline)
                Text("Indtast adgangskoden til \(NSFullUserName()) for at se slettede billeder.").font(.caption).foregroundColor(.secondary).multilineTextAlignment(.center)
                SecureField("Mac-adgangskode", text: $trashPasswordInput)
                    .textFieldStyle(.roundedBorder)
                    .frame(width: 240)
                    .focused($trashPasswordFocused)
                    .onSubmit { verifyMacPasswordAndUnlock() }
                if trashPasswordError {
                    Text("Incorrect password — try again.").font(.caption2).foregroundColor(.red)
                }
                HStack(spacing: 10) {
                    Button("Cancel") { showTrashAuthSheet = false }.keyboardShortcut(.cancelAction)
                    Button("Unlock") { verifyMacPasswordAndUnlock() }.buttonStyle(.borderedProminent).tint(.orange)
                }
            }
            .padding(24)
            .frame(width: 330)
            .background(Color(white: 0.16), in: RoundedRectangle(cornerRadius: 12))
            .overlay(RoundedRectangle(cornerRadius: 12).stroke(Color.white.opacity(0.18), lineWidth: 1))
            .shadow(radius: 24)
        }
    }

    func promptUnlockTrash() {
        trashPasswordInput = ""
        trashPasswordError = false
        showTrashAuthSheet = true
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.05) { trashPasswordFocused = true }
    }

    func verifyMacPasswordAndUnlock() {
        let ctx = LAContext()
        ctx.evaluatePolicy(.deviceOwnerAuthentication, localizedReason: "Unlock Recently Deleted photos") { success, _ in
            DispatchQueue.main.async {
                if success {
                    self.showTrashAuthSheet = false
                    self.trashPasswordInput = ""
                    self.trashPasswordError = false
                    self.trashUnlocked = true
                    let trashDir = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask).first!.appendingPathComponent("PhotoCommander/TrashPreviews")
                    if let files = try? FileManager.default.contentsOfDirectory(at: trashDir, includingPropertiesForKeys: nil).filter({ $0.pathExtension.lowercased() == "jpg" }), !files.isEmpty {
                        self.trashImages = files.sorted { $0.lastPathComponent < $1.lastPathComponent }
                    }
                } else {
                    self.trashPasswordError = true
                }
            }
        }
    }

    /// Rotate from a grid thumbnail: the whole selection when the photo is part of it, otherwise
    /// just this photo (without stealing the selection).
    func rotateFromGrid(_ asset: PHAsset, delta: Double) {
        let id = asset.localIdentifier
        let inSelection = store.isAllSelected || store.selectedAssetIDs.contains(id)
        if inSelection {
            store.rotateSelected90(delta: delta)
        } else {
            var r = store.loadSidecar(for: id) ?? EditRecipe()
            store.apply90Rotation(to: &r, delta: delta)
            store.saveSidecar(for: id, overrideRecipe: r)
            store.rotateCachedThumbnail90(for: id, delta: delta)
            store.statusText = delta > 0 ? "Roteret 90° venstre" : "Roteret 90° højre"
        }
    }

    @ViewBuilder func gridCellView(_ asset: PHAsset) -> some View {
                let isSel = store.isAllSelected || store.selectedAssetIDs.contains(asset.localIdentifier)
                let st = store.stackForAsset(asset.localIdentifier)
                FastGridCellView(
                    asset: asset,
                    isSelected: isSel,
                    showMultiCheck: isSel && store.effectiveSelectedCount > 1,
                    displayName: store.customDisplayName(for: asset),
                    stackCount: st?.memberIDs.count,
                    onToggleStack: { if let st = st { store.toggleStackCollapsed(st.id) } },
                    onDoubleTap: {
                        store.isAllSelected = false
                        if !store.selectedAssetIDs.contains(asset.localIdentifier) {
                            store.selectedAssetIDs = [asset.localIdentifier]
                        }
                        if store.selectedAsset?.localIdentifier != asset.localIdentifier {
                            store.selectAsset(asset)
                        }
                        isEditing = true; showRightInspector = true; inspectorTab = .adjustments
                    },
                    onSingleTap: {
                        let flags = NSApp.currentEvent?.modifierFlags ?? []
                        let id = asset.localIdentifier
                        if flags.contains(.command) {
                            if store.isAllSelected {
                                store.isAllSelected = false
                                store.selectedAssetIDs = Set(gridSource.map(\.localIdentifier))
                            }
                            if store.selectedAssetIDs.contains(id) {
                                store.selectedAssetIDs.remove(id)
                                if store.selectedAsset?.localIdentifier == id { store.selectedAsset = displayedGridAssets.first(where: { store.selectedAssetIDs.contains($0.localIdentifier) }) }
                            } else {
                                store.selectedAssetIDs.insert(id)
                                store.selectAsset(asset)
                            }
                        } else if flags.contains(.shift), let anchorID = store.selectedAsset?.localIdentifier,
                                  let idxA = displayedGridAssets.firstIndex(where: { $0.localIdentifier == anchorID }),
                                  let idxB = displayedGridAssets.firstIndex(where: { $0.localIdentifier == id }) {
                            store.isAllSelected = false
                            let lo = min(idxA, idxB), hi = max(idxA, idxB)
                            let rangeIDs = displayedGridAssets[lo...hi].map(\.localIdentifier)
                            store.selectedAssetIDs.formUnion(rangeIDs)
                        } else if !store.isAllSelected && store.selectedAssetIDs.count > 1 && store.selectedAssetIDs.contains(id) {
                            if store.selectedAsset?.localIdentifier != id {
                                store.selectAsset(asset)
                            }
                        } else {
                            store.isAllSelected = false
                            store.selectedAssetIDs = [id]
                            gridWindowFits(assetID: id)
                            if store.selectedAsset?.localIdentifier != id {
                                store.selectAsset(asset)
                            }
                        }
                    },
                    onRotateLeft: { rotateFromGrid(asset, delta: 90.0) },
                    onRotateRight: { rotateFromGrid(asset, delta: -90.0) }
                ).equatable()
                .contextMenu {
                    Button("Edit Photo") { store.selectOnly(asset); isEditing = true; showRightInspector = true; inspectorTab = .adjustments }
                    Button("Rotate Left (⌘R)") { store.selectOnly(asset); store.rotate90CCW() }
                    Button("Rotate Right (⌥⌘R)") { store.selectOnly(asset); store.rotate90CW() }
                    Menu {
                        ForEach(store.installedExternalEditors(), id: \.1) { appName, appURL in
                            Button(appName) {
                                store.selectAsset(asset)
                                store.editSelectedWithExternalApp(appURL: appURL)
                            }
                        }
                        Divider()
                        Button("Choose Application...") {
                            store.selectAsset(asset)
                            store.editSelectedWithExternalApp(appURL: nil)
                        }
                    } label: { Label("Edit With", systemImage: "arrow.up.forward.app") }
                    Button(action: {
                        if !(store.isAllSelected || store.selectedAssetIDs.contains(asset.localIdentifier)) {
                            store.selectedAssetIDs = [asset.localIdentifier]
                            store.selectAsset(asset)
                        }
                        store.showExportDialog()
                    }) { Label(store.effectiveSelectedCount > 1 ? "Export \(store.effectiveSelectedCount) Photos (JPG / TIFF / PNG)..." : "Export as JPG / TIFF / PNG...", systemImage: "photo.badge.arrow.down") }
                    Button(action: {
                        if !(store.isAllSelected || store.selectedAssetIDs.contains(asset.localIdentifier)) {
                            store.selectedAssetIDs = [asset.localIdentifier]
                            store.selectAsset(asset)
                        }
                        store.shareSelectedAssets()
                    }) {
                        Label(store.effectiveSelectedCount > 1 ? "Share \(store.effectiveSelectedCount) Photos..." : "Share...", systemImage: "square.and.arrow.up")
                    }
                    Button(action: {
                        if !(store.isAllSelected || store.selectedAssetIDs.contains(asset.localIdentifier)) {
                            store.selectedAssetIDs = [asset.localIdentifier]
                            store.selectAsset(asset)
                        }
                        photoRenameText = store.customDisplayName(for: asset)
                        showPhotoRenameSheet = true
                    }) {
                        Label(store.effectiveSelectedCount > 1 ? "Rename \(store.effectiveSelectedCount) Photos..." : "Rename Photo...", systemImage: "pencil")
                    }
                    if store.effectiveSelectedCount >= 2 && (store.isAllSelected || store.selectedAssetIDs.contains(asset.localIdentifier)) {
                        Button(action: { store.openPanoramaPreview() }) { Label("Stitch Panorama (\(store.effectiveSelectedCount) Photos)...", systemImage: "pano") }
                        Button(action: { showHDRMergeSheet = true }) { Label(L("Merge HDR Exposures (\(store.effectiveSelectedCount) Photos)..."), systemImage: "sun.max.trianglebadge.exclamationmark.fill") }
                        Button(action: { store.openFocusStackPreview() }) { Label("Focus Stack (\(store.effectiveSelectedCount) Photos)...", systemImage: "square.3.layers.3d.down.forward") }
                        Divider()
                        Menu {
                            ForEach(store.albumTree.filter { !$0.isFolder && !$0.id.hasPrefix("SMART_") && !$0.id.hasPrefix("MEDIA_") && !$0.id.hasPrefix("OTHER_") && $0.id != "ALL_PHOTOS" && $0.id != "RECENTLY_DELETED" }) { node in
                                Button(node.title) { store.addSelectedAssetsToAlbum(collectionID: node.id) }
                            }
                        } label: { Label("Add to Album", systemImage: "folder.badge.plus") }
                        if store.selectedAlbumID != "ALL_PHOTOS" && !store.selectedAlbumID.hasPrefix("SMART_") && !store.selectedAlbumID.hasPrefix("MEDIA_") && !store.selectedAlbumID.hasPrefix("OTHER_") {
                            Button(action: { store.removeSelectedAssetsFromCurrentAlbum() }) { Label("Remove from Current Album", systemImage: "folder.badge.minus") }
                        }
                        
                        Button(action: { store.exportUnmodifiedOriginals() }) { Label("Export Unmodified Originals...", systemImage: "square.and.arrow.up.on.square") }
                        Button(action: { store.toggleHiddenInApplePhotos() }) { Label("Hide / Unhide in Apple Photos", systemImage: "eye.slash") }
                        Button(action: { store.revertSelectedToOriginalInApplePhotos() }) { Label("Revert to Original in Apple Photos", systemImage: "arrow.uturn.backward.circle") }
                        Button("Delete in Apple Photos...", role: .destructive) { store.deleteSelectedInApplePhotos() }
                        Button("Stack Selected (\(store.effectiveSelectedCount) Photos)") { store.stackSelectedAssets() }
                    }
                    Button("Auto-Stack by Capture Time...") { showAutoStackSheet = true }
                    if let st = store.stackForAsset(asset.localIdentifier) {
                        Button(st.isCollapsed ? "Expand Stack (\(st.memberIDs.count))" : "Collapse Stack") { store.toggleStackCollapsed(st.id) }
                        if st.pickID != asset.localIdentifier { Button("Promote to Stack Pick") { store.promoteToStackPick(asset.localIdentifier) } }
                        Button("Unstack") { store.unstackSelectedAssets() }
                    }
                    Button("New Album from Selected") {
                        if !(store.isAllSelected || store.selectedAssetIDs.contains(asset.localIdentifier)) { store.selectedAssetIDs = [asset.localIdentifier]; store.selectAsset(asset) }
                        targetParentFolderID = nil; newItemTitle = ""; createSheetMode = 2
                    }
                    Divider()
                    Button("Auto-Remove Sensor Dust (\(max(1, store.effectiveSelectedCount)) Selected)") {
                        if !(store.isAllSelected || store.selectedAssetIDs.contains(asset.localIdentifier)) { store.selectedAssetIDs = [asset.localIdentifier]; store.selectAsset(asset) }
                        store.batchAutoDetectDust()
                    }
                    Button("Lift Adjustments") { store.liftFromAsset(asset) }
                    Button("Stamp Adjustments (\(max(1, store.effectiveSelectedCount)) Selected)") {
                        if !(store.isAllSelected || store.selectedAssetIDs.contains(asset.localIdentifier)) { store.selectedAssetIDs = [asset.localIdentifier]; store.selectAsset(asset) }
                        store.stampToSelectedAssets()
                    }.disabled(store.liftedRecipe == nil)
                    Divider()
                    if store.selectedAlbumID == "RECENTLY_DELETED" {
                        Button("Open Apple Photos to Recover...") {
                            if let url = URL(string: "photos://") { NSWorkspace.shared.open(url) }
                        }
                        Button("Delete Permanently (\(max(1, store.effectiveSelectedCount)))", role: .destructive) {
                            if !(store.isAllSelected || store.selectedAssetIDs.contains(asset.localIdentifier)) { store.selectedAssetIDs = [asset.localIdentifier]; store.selectAsset(asset) }
                            store.deleteSelectedAssets()
                        }
                    } else {
                        if store.selectedAlbumID != "ALL_PHOTOS" && !store.selectedAlbumID.hasPrefix("SMART_") && !store.isFolderID(store.selectedAlbumID) {
                            Button("Remove from Album") {
                                if !(store.isAllSelected || store.selectedAssetIDs.contains(asset.localIdentifier)) { store.selectedAssetIDs = [asset.localIdentifier]; store.selectAsset(asset) }
                                store.removeSelectedFromCurrentAlbum()
                            }
                        }
                        Button("Move to Trash (\(max(1, store.effectiveSelectedCount)))", role: .destructive) {
                            if !(store.isAllSelected || store.selectedAssetIDs.contains(asset.localIdentifier)) { store.selectedAssetIDs = [asset.localIdentifier]; store.selectAsset(asset) }
                            store.deleteSelectedAssets()
                        }
                    }
                }
    }

    var gridAndMapView: some View {
        VStack(spacing: 0) {
            if activeTab == 1 { PlacesMapView(store: store) { _ in isEditing = true; showRightInspector = true; inspectorTab = .adjustments } }
            else {
                if store.selectedAlbumID == "COLLECTIONS_HOME" {
                    CollectionsOverviewView(store: store, smartSearch: smartSearch, onSelectCollection: { cid in activeTab = 0; store.selectedAlbumID = cid; if cid.hasPrefix("MEMORY_") { showMemorySlideshow = true }; if cid == "RECENTLY_DELETED" && !trashUnlocked { promptUnlockTrash() } }, onOpenMap: { activeTab = 1 }, onOpenPeople: { activeTab = 0; store.selectedAlbumID = "PEOPLE_ALL" })
                } else if store.selectedAlbumID == "PEOPLE_ALL" || store.selectedAlbumID == "PEOPLE_OVERVIEW" {
                    PeopleOverviewView(smartSearch: smartSearch) { personID in activeTab = 0; searchQuery = ""; debouncedSearchTokens = []; store.selectedAlbumID = personID; store.loadAssets() }
                } else if store.selectedAlbumID == "ALL_ALBUMS" {
                    AllAlbumsGridView(store: store) { cid in activeTab = 0; store.selectedAlbumID = cid }
                } else if (store.selectedAlbumID.hasPrefix("PERSON_") || store.selectedAlbumID.hasPrefix("GROUP_")) {
                    VStack(spacing: 0) {
                        PersonDetailHeaderBar(smartSearch: smartSearch, personID: store.selectedAlbumID) {
                            store.selectedAlbumID = "PEOPLE_ALL"
                        }
                        ScrollView {
                            LazyVGrid(columns: [GridItem(.adaptive(minimum: CGFloat(thumbSize)), spacing: 16)], spacing: 16) {
                                ForEach(displayedGridAssets, id: \.localIdentifier) { asset in
                                    gridCellView(asset)
                                }
                            }
                            .padding(20)
                            .frame(maxWidth: .infinity, minHeight: 500, alignment: .top)
                        }
                    }
                } else if store.selectedAlbumID == "MEMORIES_ALL" {
                    MemoriesOverviewView(smartSearch: smartSearch) { mid in activeTab = 0; store.selectedAlbumID = mid; showMemorySlideshow = true }
                } else if store.selectedAlbumID.hasPrefix("MEMORY_") && showMemorySlideshow {
                    let mem = smartSearch.memories.first(where: { $0.id == store.selectedAlbumID })
                    MemorySlideshowPlayerView(
                        memoryID: store.selectedAlbumID,
                        title: mem?.title ?? "Minde",
                        subtitle: mem?.subtitle ?? "",
                        onClose: { showMemorySlideshow = false; store.selectedAlbumID = "COLLECTIONS_HOME" },
                        onShowGrid: { showMemorySlideshow = false }
                    )
                } else if store.selectedAlbumID.hasPrefix("MEMORY_") {
                    VStack(spacing: 0) {
                        MemoryDetailHeaderBar(smartSearch: smartSearch, memoryID: store.selectedAlbumID, onBack: {
                            store.selectedAlbumID = "MEMORIES_ALL"
                        }, onPlaySlideshow: {
                            showMemorySlideshow = true
                        })
                        ScrollView {
                            LazyVGrid(columns: [GridItem(.adaptive(minimum: CGFloat(150), maximum: CGFloat(150) + 60), spacing: 8)], spacing: 8) {
                                ForEach(displayedGridAssets, id: \.localIdentifier) { asset in
                                    FastGridCellView(
                                        asset: asset,
                                        isSelected: store.selectedAssetIDs.contains(asset.localIdentifier),
                                        showMultiCheck: store.selectedAssetIDs.count > 1 && store.selectedAssetIDs.contains(asset.localIdentifier),
                                        displayName: (asset.value(forKey: "filename") as? String) ?? "",
                                        stackCount: nil,
                                        onToggleStack: {},
                                        onDoubleTap: { store.selectAsset(asset); isEditing = true; showRightInspector = true },
                                        onSingleTap: { store.selectAsset(asset) }
                                    ).equatable()
                                }
                            }.padding(10)
                        }
                    }
                } else if store.selectedAlbumID == "RECENTLY_DELETED" && trashUnlocked {
                    ScrollView {
                        LazyVGrid(columns: [GridItem(.adaptive(minimum: CGFloat(150), maximum: CGFloat(150) + 60), spacing: 8)], spacing: 8) {
                            ForEach(trashImages.map(\.path), id: \.self) { path in
                                let url = URL(fileURLWithPath: path)
                                VStack(spacing: 4) {
                                    if let nsImg = NSImage(contentsOf: url) {
                                        Image(nsImage: nsImg).resizable().scaledToFill().frame(width: CGFloat(150), height: CGFloat(150)).clipped().cornerRadius(4)
                                    } else {
                                        RoundedRectangle(cornerRadius: 4).fill(Color.white.opacity(0.08)).frame(width: CGFloat(150), height: CGFloat(150))
                                            .overlay(Image(systemName: "photo").foregroundColor(.secondary))
                                    }
                                    Text(url.lastPathComponent).font(.system(size: 10)).lineLimit(1).foregroundColor(.secondary)
                                }
                            }
                        }.padding(10)
                    }
                } else if store.selectedAlbumID == "RECENTLY_DELETED" {
                    VStack(spacing: 14) {
                        Spacer()
                        Image(systemName: "lock.shield.fill").font(.system(size: 42)).foregroundColor(.orange)
                        Text("Recently Deleted is locked").font(.headline)
                        Text("Indtast adgangskoden til \(NSFullUserName()) for at se de \(smartSearch.otherCounts["RECENTLY_DELETED"] ?? 0) slettede billeder.").font(.caption).foregroundColor(.secondary).multilineTextAlignment(.center).frame(maxWidth: 340)
                        HStack(spacing: 8) {
                            SecureField("Mac-adgangskode", text: $trashPasswordInput)
                                .textFieldStyle(.roundedBorder)
                                .frame(width: 210)
                                .onSubmit { verifyMacPasswordAndUnlock() }
                            Button("Unlock") { verifyMacPasswordAndUnlock() }
                                .buttonStyle(.borderedProminent)
                                .tint(.orange)
                        }
                        if trashPasswordError {
                            Text("Incorrect password — try again.").font(.caption2).foregroundColor(.red)
                        }
                        Spacer()
                    }.frame(maxWidth: .infinity, maxHeight: .infinity)
                } else {
                ScrollView {
                    LazyVGrid(columns: [GridItem(.adaptive(minimum: CGFloat(thumbSize)), spacing: 16)], spacing: 16) {
                        ForEach(displayedGridAssets, id: \.localIdentifier) { asset in
                            gridCellView(asset)
                        }
                    }
                    .padding(20)
                    .frame(maxWidth: .infinity, minHeight: 500, alignment: .top)
                }
                .contentShape(Rectangle())
                .onTapGesture {
                    if store.effectiveSelectedCount > 0 {
                        store.clearSelection()
                    }
                }
                .dropDestination(for: URL.self) { urls, _ in
                    store.importURLs(urls, targetCollectionID: store.selectedAlbumID)
                    return true
                }
                }
            }
        }
            .sheet(isPresented: $store.showPanoramaSheet) { PanoramaPreviewSheet(store: store) }
            .sheet(isPresented: $showHDRMergeSheet) { HDRMergePreviewSheet(store: store, isPresented: $showHDRMergeSheet) }
            .sheet(isPresented: $showKeywordManager) { KeywordManagerSheet(store: store, isPresented: $showKeywordManager) }
            .sheet(isPresented: $showLicensesSheet) { OpenSourceLicensesSheet(isPresented: $showLicensesSheet) }
            .sheet(item: $renameVersionTarget) { ver in VStack(spacing: 12) { Text("Rename Photo Version").font(.headline); TextField("Version Name", text: $versionRenameDraft).textFieldStyle(.roundedBorder).frame(width: 260); HStack { Button("Cancel") { renameVersionTarget = nil }; Button("Save") { store.renameVersion(ver.id, to: versionRenameDraft); renameVersionTarget = nil }.buttonStyle(.borderedProminent).tint(.orange) } }.padding(20) }
            .sheet(isPresented: $store.showFocusStackSheet) { FocusStackPreviewSheet(store: store) }
            .sheet(isPresented: $showPhotoRenameSheet) {
            VStack(alignment: .leading, spacing: 14) {
                let count = max(1, store.effectiveSelectedCount)
                Label(count > 1 ? "Batch Rename \(count) Photos" : "Rename Photo", systemImage: "pencil")
                    .font(.headline).foregroundColor(.orange)
                Text(count > 1 ? "Photos will be numbered sequentially (e.g. Name_001, Name_002):" : "Enter a new name for this photo:")
                    .font(.caption).foregroundColor(.secondary)
                TextField("New photo name", text: $photoRenameText)
                    .textFieldStyle(.roundedBorder)
                    .onSubmit {
                        store.renameSelectedAssets(baseName: photoRenameText)
                        showPhotoRenameSheet = false
                    }
                HStack {
                    Spacer()
                    Button("Cancel") { showPhotoRenameSheet = false }
                    Button("Save Name") {
                        store.renameSelectedAssets(baseName: photoRenameText)
                        showPhotoRenameSheet = false
                    }
                    .buttonStyle(.borderedProminent).tint(.orange)
                }
            }
            .padding(20)
            .frame(width: 380)
        }
        .sheet(isPresented: $showAutoStackSheet) {
                VStack(alignment: .leading, spacing: 14) {
                    Text("Auto-Stack by Capture Time").font(.headline)
                    Text("Group bursts, brackets, and panoramas shot within:").font(.caption).foregroundColor(.secondary)
                    HStack {
                        Slider(value: $autoStackSeconds, in: 1...30, step: 1)
                        Text("\(Int(autoStackSeconds)) sec").font(.body.monospacedDigit()).frame(width: 55)
                    }
                    HStack {
                        Button("Cancel") { showAutoStackSheet = false }; Spacer()
                        Button("Auto-Stack") { store.autoStackByTime(maxGapSeconds: autoStackSeconds); showAutoStackSheet = false }.buttonStyle(.borderedProminent).tint(.orange)
                    }
                }.padding(20).frame(width: 340)
            }
    }

    var viewerCanvas: some View {
        ZStack {
            isFullScreen ? Color.black : (appearanceMode == 2 ? Color(nsColor: .underPageBackgroundColor) : Color(white: 0.11))
            if let player = store.videoPlayer, store.selectedAsset?.mediaType == .video {
                ApertureVideoPlayerView(player: player)
                    .padding(isFullScreen ? 0 : 12)
            }
            let activeImg = store.selectedAsset?.mediaType == .video ? nil : (showBefore ? store.originalImage : store.previewImage)
            if let img = activeImg {
                if isLoupeZoom {
                    ScrollView([.horizontal, .vertical]) {
                        if splitCompare, let orig = store.originalImage, let edited = store.previewImage {
                            SplitCompareCurtain(beforeImage: orig, afterImage: edited, position: $splitPosition, isLoupe: true)
                        } else {
                            Image(nsImage: img).allowedDynamicRange(.high)
                        }
                    }
                } else {
                    Group {
                        if splitCompare, let orig = store.originalImage, let edited = store.previewImage {
                            SplitCompareCurtain(beforeImage: orig, afterImage: edited, position: $splitPosition, isLoupe: false)
                        } else {
                            MetalLivePreviewView(store: store, fallbackImage: img, showBefore: showBefore, assetID: store.selectedAsset?.localIdentifier ?? "").equatable()
                        }
                    }
                        .overlay {
                            if store.activeBrushTool > 0 {
                                BrushCursorOverlay(store: store, isDraggingBrush: $isDraggingBrush)
                            }
                            let anyPick = store.activeCanvasPicker != .none || store.isPickingWhiteBalance || store.isPickingHSLColor || store.isPickingTargetColor
                            if store.activeBrushTool == 0 && !showApertureLoupe && (anyPick || store.wbPinPoint != nil) {
                                GeometryReader { geo in
                                    let gw = max(1, geo.size.width), gh = max(1, geo.size.height)
                                    let iSz = store.previewImage?.size ?? store.originalImage?.size ?? CGSize(width: gw, height: gh)
                                    let sc = min(gw / max(1, iSz.width), gh / max(1, iSz.height))
                                    let w = max(1, iSz.width * sc), h = max(1, iSz.height * sc)
                                    let ox = (gw - w) * 0.5, oy = (gh - h) * 0.5
                                    let mapPt: (CGPoint) -> CGPoint = { p in
                                        CGPoint(x: max(0, min(1, (p.x * gw - ox) / w)), y: max(0, min(1, (p.y * gh - oy) / h)))
                                    }
                                    ZStack {
                                        if anyPick {
                                            EyedropperCursorView(usePinCursor: true) { rawPt, dr in
                                                let pt = mapPt(rawPt)
                                                if store.isPickingWhiteBalance { store.pickWhiteBalance(at: pt, isDragging: dr) }
                                                else if store.isPickingHSLColor { store.pickHSLColor(at: pt, isDragging: dr) }
                                                else if store.isPickingTargetColor { store.pickTargetColor(at: pt, isDragging: dr) }
                                                else { store.handleCanvasPicker(at: pt, isDragging: dr) }
                                            }
                                        }
                                        if let pin = store.wbPinPoint {
                                            let px = max(14, min(gw - 14, ox + pin.x * w))
                                            let py = max(14, min(gh - 14, oy + pin.y * h))
                                            ZStack {
                                                // Exact sample tip dot at (px, py)
                                                Circle()
                                                    .fill(Color.white)
                                                    .frame(width: 5, height: 5)
                                                    .overlay(Circle().stroke(Color.black, lineWidth: 1))
                                                    .position(x: px, y: py)

                                                // Drop-pin / Eyedropper head planted right above the sample tip
                                                VStack(spacing: 2) {
                                                    HStack(spacing: 4) {
                                                        Image(systemName: "eyedropper.halffull")
                                                            .font(.system(size: 11, weight: .bold))
                                                        Text(String(format: "%.0fK", store.recipe.warmth))
                                                            .font(.system(size: 10, weight: .bold).monospacedDigit())
                                                    }
                                                    .foregroundColor(.black)
                                                    .padding(.horizontal, 7)
                                                    .padding(.vertical, 3)
                                                    .background(Color(red: 1.0, green: 0.82, blue: 0.25), in: Capsule())
                                                    .overlay(Capsule().stroke(Color.black.opacity(0.75), lineWidth: 1))
                                                    .shadow(color: .black.opacity(0.6), radius: 3, y: 1)

                                                    Image(systemName: "arrowtriangle.down.fill")
                                                        .font(.system(size: 8))
                                                        .foregroundColor(Color(red: 1.0, green: 0.82, blue: 0.25))
                                                        .shadow(color: .black.opacity(0.7), radius: 1)
                                                }
                                                .position(x: px, y: max(22, py - 20))
                                            }
                                            .overlay(EyedropperCursorView(usePinCursor: false).allowsHitTesting(false))
                                            .gesture(
                                                DragGesture(minimumDistance: 0)
                                                    .onChanged { v in
                                                        store.pickWhiteBalance(at: CGPoint(x: (v.location.x - ox) / w, y: (v.location.y - oy) / h), isDragging: true)
                                                    }
                                                    .onEnded { v in
                                                        store.pickWhiteBalance(at: CGPoint(x: (v.location.x - ox) / w, y: (v.location.y - oy) / h), isDragging: false)
                                                    }
                                            )
                                        }
                                    }
                                }
                            }
                        }
                        .overlay {
                            StraightenGridOverlay(
                                angle: store.recipe.straightenAngle,
                                imageSize: store.previewImage?.size ?? store.originalImage?.size ?? .zero,
                                forceVisible: showSpiritLevel
                            )
                            if visualizeSpots && !showBefore {
                                Image(nsImage: makeSpotVisualizeImage(from: img))
                                    .resizable()
                                    .scaledToFit()
                                    .allowsHitTesting(false)
                            }
                            if showApertureLoupe {
                                ApertureLoupeOverlay(image: img, isPresented: $showApertureLoupe)
                            }
                        }
                        .padding(isFullScreen ? 8 : 16)
                }
            } else if store.selectedAsset?.mediaType != .video { ProgressView("Loading...").foregroundColor(.gray) }
            if showSpiritLevel {
                VStack {
                    Spacer()
                    HStack(spacing: 10) {
                        Image(systemName: "level").foregroundColor(.orange)
                        Slider(value: Binding(get: { store.recipe.straightenAngle }, set: { store.recipe.straightenAngle = $0; store.renderPreview(isInteractive: true) }), in: -45...45).frame(width: 190).controlSize(.small)
                        Text(String(format: "%.1f°", store.recipe.straightenAngle)).font(.system(size: 11, weight: .bold).monospacedDigit()).frame(width: 46)
                        Button("0°") { store.recipe.straightenAngle = 0; store.renderPreview() }.controlSize(.small)
                        Button("Done") { showSpiritLevel = false; store.renderPreview() }.buttonStyle(.borderedProminent).tint(.orange).controlSize(.small)
                    }
                    .padding(.horizontal, 12).padding(.vertical, 7)
                    .background(.ultraThinMaterial, in: Capsule())
                    .overlay(Capsule().stroke(Color.orange.opacity(0.6), lineWidth: 1))
                    .padding(.bottom, 14)
                }
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .contextMenu {
            if store.selectedAsset != nil && store.activeBrushTool == 0 && !store.isPickingWhiteBalance {
                Button("Back to Grid") { isEditing = false }
                Divider()
                Button("Copy Adjustments") { store.liftedRecipe = store.recipe; store.statusText = "Copied adjustments!" }
                Button("Paste Adjustments") { store.stampToSelectedAssets() }.disabled(store.liftedRecipe == nil)
                Button("Revert to Original") { store.revertToOriginal() }
                Divider()
                if store.selectedAlbumID == "RECENTLY_DELETED" {
                    Button("Open Apple Photos to Recover...") {
                        if let url = URL(string: "photos://") { NSWorkspace.shared.open(url) }
                    }
                    Button("Delete Permanently", role: .destructive) {
                        store.deleteSelectedAssets()
                    }
                } else {
                    if store.selectedAlbumID != "ALL_PHOTOS" && !store.selectedAlbumID.hasPrefix("SMART_") && !store.isFolderID(store.selectedAlbumID) {
                        Button("Remove from Album") {
                            store.removeSelectedFromCurrentAlbum()
                        }
                    }
                    Button("Move to Trash", role: .destructive) {
                        store.deleteSelectedAssets()
                    }
                }
            }
        }
    }

    var visibleTreeRows: [SidebarNode] {
        var result: [SidebarNode] = []
        func walk(_ nodes: [SidebarNode], depth: Int) {
            for var node in nodes {
                node.depth = depth
                result.append(node)
                if node.isFolder && expandedFolderIDs.contains(node.id), let kids = node.children {
                    walk(kids, depth: depth + 1)
                }
            }
        }
        walk(store.albumTree, depth: 0)
        return result
    }

    func sidebarRow(id: String, title: String, icon: String, isFolder: Bool, depth: Int) -> some View {
        let isSelected = (store.selectedAlbumID == id)
        let isDropHover = (hoveredDropID == id)
        return HStack(spacing: 6) {
            if isFolder {
                Image(systemName: expandedFolderIDs.contains(id) ? "chevron.down" : "chevron.right")
                    .font(.caption2.bold())
                    .foregroundColor(.secondary)
                    .frame(width: 12)
                    .onTapGesture {
                        if expandedFolderIDs.contains(id) { expandedFolderIDs.remove(id) }
                        else { expandedFolderIDs.insert(id) }
                    }
            } else {
                Spacer().frame(width: 12)
            }
            if isFolder {
                Image(systemName: "folder")
                    .font(.system(size: 15, weight: .medium))
                    .foregroundColor(Color(red: 0.24, green: 0.62, blue: 0.98))
                    .frame(width: 22)
            } else {
                AlbumCoverThumbView(collectionID: id, fallbackIcon: icon)
            }
            Text(title)
                .font(.system(size: 13, weight: isSelected ? .medium : .regular))
                .lineLimit(1)
                .foregroundColor(.white.opacity(0.92))
            Spacer()
        }
        .padding(.vertical, 5)
        .padding(.horizontal, 8)
        .padding(.leading, CGFloat(depth * 14))
        .background(
            RoundedRectangle(cornerRadius: 8)
                .fill(isDropHover ? Color(red: 0.24, green: 0.62, blue: 0.98).opacity(0.30) : (isSelected ? Color.white.opacity(0.16) : Color.clear))
        )
        .overlay(
            RoundedRectangle(cornerRadius: 6)
                .stroke(isDropHover ? Color.orange : Color.clear, lineWidth: 1.5)
        )
        .contentShape(Rectangle())
        .onTapGesture {
            if isFolder {
                if expandedFolderIDs.contains(id) { expandedFolderIDs.remove(id) }
                else { expandedFolderIDs.insert(id) }
            }
            store.selectedAlbumID = id
        }
        .onDrop(of: [.fileURL, .plainText, .utf8PlainText], isTargeted: Binding(
            get: { hoveredDropID == id },
            set: { hoveredDropID = $0 ? id : (hoveredDropID == id ? nil : hoveredDropID) }
        )) { providers in
            handleDrop(providers, onto: id)
        }
        .onDrag {
            guard id != "ALL_PHOTOS" && id != "RECENTLY_DELETED" else { return NSItemProvider() }
            return NSItemProvider(object: ("SIDEBAR:" + id) as NSString)
        }
        .contextMenu {
            if id == "RECENTLY_DELETED" {
                Button("Empty Trash...", role: .destructive) {
                    store.emptyTrash()
                }
            } else if isFolder {
                Button("New Sub-Folder Inside") { targetParentFolderID = id; newItemTitle = ""; createSheetMode = 1 }
                Button("New Album Inside") { targetParentFolderID = id; newItemTitle = ""; createSheetMode = 2 }
                Divider()
            } else if id != "ALL_PHOTOS" && id != "RECENTLY_DELETED" && !id.hasPrefix("SMART_") {
                Button("Add Selected Photos Here") { store.addSelectedPhotos(toAlbumID: id) }
                Divider()
            }
            if id != "ALL_PHOTOS" && id != "RECENTLY_DELETED" && (!id.hasPrefix("SMART_") || id.hasPrefix("SMART_CUSTOM_") || store.loadCustomSmartAlbums().contains(where: { $0.id == id })) {
                Button("Rename...") {
                    renameTargetID = id
                    renameText = title
                }
                Button("Delete...", role: .destructive) {
                    deleteTarget = DeleteItem(id: id, title: title, isFolder: isFolder)
                }
                Divider()
            }
            Button("Import Photos / Folders Here...") { store.selectedAlbumID = id; store.importFilesFromPanel() }
            Divider()
            Button("New Top-Level Folder") { targetParentFolderID = nil; newItemTitle = ""; createSheetMode = 1 }
            Button("New Top-Level Album") { targetParentFolderID = nil; newItemTitle = ""; createSheetMode = 2 }
            Button("New Smart Album") { newItemTitle = ""; smartRules = [SmartRule()]; smartMatchAll = true; createSheetMode = 3 }
            if id.hasPrefix("SMART_"), let rule = store.loadCustomSmartAlbums().first(where: { $0.id == id }) {
                Divider()
                Button("Edit Smart Album...") {
                    editingSmartID = id
                    newItemTitle = rule.title
                    newSmartCriterion = rule.criterion
                    newSmartKeyword = rule.keyword ?? ""
                    smartRules = rule.rules?.isEmpty == false ? (rule.rules ?? []) : [SmartRule()]
                    smartMatchAll = rule.matchAll ?? true
                    createSheetMode = 4
                }
                Button("Delete Smart Album", role: .destructive) { store.deleteCustomSmartAlbum(id: id) }
            }
        }
    }


    func operators(for field: SmartRuleField) -> [SmartRuleOperator] {
        switch field {
        case .photo, .gps: return [.isEqual, .isNotEqual]
        case .album: return [.includes, .excludes]
        case .dateAdded, .dateCaptured: return [.withinLast, .notWithinLast]
        case .rating: return [.atLeast, .atMost, .isEqual]
        default: return [.includes, .excludes]
        }
    }

    func handleDrop(_ providers: [NSItemProvider], onto collectionID: String) -> Bool {
        var fileURLs: [URL] = []
        var assetIDs: [String] = []
        let group = DispatchGroup()
        for p in providers {
            if p.hasItemConformingToTypeIdentifier("public.file-url") {
                group.enter()
                p.loadItem(forTypeIdentifier: "public.file-url", options: nil) { item, _ in
                    if let data = item as? Data, let url = URL(dataRepresentation: data, relativeTo: nil) {
                        fileURLs.append(url)
                    } else if let url = item as? URL {
                        fileURLs.append(url)
                    }
                    group.leave()
                }
            } else if p.hasItemConformingToTypeIdentifier("public.plain-text") {
                group.enter()
                p.loadItem(forTypeIdentifier: "public.plain-text", options: nil) { item, _ in
                    if let str = item as? String { assetIDs.append(str) }
                    else if let data = item as? Data, let str = String(data: data, encoding: .utf8) { assetIDs.append(str) }
                    group.leave()
                }
            }
        }
        group.notify(queue: .main) {
            if !fileURLs.isEmpty {
                store.importURLs(fileURLs, targetCollectionID: collectionID)
            } else if let first = assetIDs.first, first.hasPrefix("SIDEBAR:") {
                let srcID = String(first.dropFirst("SIDEBAR:".count))
                var destFolderID: String? = nil
                if collectionID == "ROOT_FOLDERS" {
                    destFolderID = nil
                } else if store.isFolderID(collectionID) {
                    destFolderID = collectionID
                } else {
                    func findParent(of target: String, in nodes: [SidebarNode]) -> String? {
                        for n in nodes where n.isFolder {
                            if let kids = n.children {
                                if kids.contains(where: { $0.id == target }) { return n.id }
                                if let sub = findParent(of: target, in: kids) { return sub }
                            }
                        }
                        return nil
                    }
                    destFolderID = findParent(of: collectionID, in: store.albumTree)
                }
                store.moveCollection(sourceID: srcID, toFolderID: destFolderID)
                if let fid = destFolderID { expandedFolderIDs.insert(fid) }
            } else if !assetIDs.isEmpty {
                let splitIDs = assetIDs.flatMap { $0.split(separator: ",").map(String.init) }
                store.selectedAssetIDs = Set(splitIDs)
                if store.isFolderID(collectionID) {
                    targetParentFolderID = collectionID
                    newItemTitle = ""
                    createSheetMode = 2
                } else {
                    store.addSelectedPhotos(toAlbumID: collectionID)
                }
            }
        }
        return true
    }

    var apertureCenterControlBar: some View {
        let selCount = store.isAllSelected ? displayedGridAssets.count : (!store.selectedAssetIDs.isEmpty ? store.selectedAssetIDs.count : (store.selectedAsset != nil ? 1 : 0))
        return HStack(spacing: 10) {
            if isEditing {
                Button(action: { store.activeBrushTool = 0; store.isPickingWhiteBalance = false; isEditing = false; activeTab = 0 }) {
                    Label("Grid", systemImage: "square.grid.2x2").font(.system(size: 11, weight: .semibold))
                }.buttonStyle(.borderedProminent).tint(.orange).controlSize(.small)
                Divider().frame(height: 14)
            } else if selCount == 1, let a = store.selectedAsset {
                Button(action: { if store.selectedAsset?.localIdentifier != a.localIdentifier { store.selectAsset(a) }; isEditing = true; showRightInspector = true; inspectorTab = .adjustments; activeTab = 0 }) {
                    Label("Edit", systemImage: "slider.horizontal.3").font(.system(size: 11, weight: .semibold))
                }.buttonStyle(.borderedProminent).tint(.orange).controlSize(.small)
                Divider().frame(height: 14)
            }
            if isEditing || selCount == 1 {
                HStack(spacing: 4) {
                    Button(action: { stepPhoto(-1) }) { Image(systemName: "chevron.left") }.keyboardShortcut(.leftArrow, modifiers: []).controlSize(.small)
                    Button(action: { stepPhoto(1) }) { Image(systemName: "chevron.right") }.keyboardShortcut(.rightArrow, modifiers: []).controlSize(.small)
                }
                Divider().frame(height: 14)
                if isEditing {
                    Button(action: { showBefore.toggle(); if showBefore { splitCompare = false } }) { Image(systemName: "rectangle.on.rectangle").foregroundColor(showBefore ? .orange : .primary) }.controlSize(.small)
                    Button(action: { splitCompare.toggle(); if splitCompare { showBefore = false } }) { Image(systemName: "square.split.2x1").foregroundColor(splitCompare ? .orange : .primary) }.keyboardShortcut("\\", modifiers: []).controlSize(.small)
                    Button(action: { showApertureLoupe.toggle() }) { Image(systemName: "loupe").foregroundColor(showApertureLoupe ? .orange : .primary) }.controlSize(.small)
                } else {
                    Button(action: { store.rotate90CCW() }) { Image(systemName: "rotate.left") }.controlSize(.small).help("Rotate Left (⌘R)")
                    Button(action: { store.rotate90CW() }) { Image(systemName: "rotate.right") }.controlSize(.small).help("Rotate Right (⌥⌘R)")
                    Button(action: { store.shareSelectedAssets() }) { Image(systemName: "square.and.arrow.up") }.controlSize(.small)
                }
                Button(action: { store.toggleFavorite() }) { Image(systemName: (store.selectedAsset != nil && store.isAssetFavorite(store.selectedAsset!)) ? "heart.fill" : "heart").foregroundColor((store.selectedAsset != nil && store.isAssetFavorite(store.selectedAsset!)) ? .red : .primary) }.keyboardShortcut(".", modifiers: []).controlSize(.small)
                Button(action: { store.deleteSelectedAssets() }) { Image(systemName: "trash") }.controlSize(.small)
            } else if selCount >= 2 {
                Button(action: { store.stackSelectedAssets() }) { Label("Stack (\(selCount))", systemImage: "square.stack").font(.system(size: 11, weight: .medium)) }.controlSize(.small)
                // Batch rotate: rotates every selected photo (all photos when the whole album is selected).
                Button(action: { store.rotate90CCW() }) { Image(systemName: "rotate.left") }.controlSize(.small).help("Rotate \(selCount) Photos Left (⌘R)")
                Button(action: { store.rotate90CW() }) { Image(systemName: "rotate.right") }.controlSize(.small).help("Rotate \(selCount) Photos Right (⌥⌘R)")
                Button(action: { store.toggleFavorite() }) { Image(systemName: "heart") }.controlSize(.small)
                Button(action: { store.shareSelectedAssets() }) { Image(systemName: "square.and.arrow.up") }.controlSize(.small)
                Button(action: { store.deleteSelectedAssets() }) { Image(systemName: "trash") }.controlSize(.small)
                Divider().frame(height: 14)
                Button("Deselect") { store.clearSelection() }.buttonStyle(.plain).font(.system(size: 11)).foregroundColor(.orange)
            }
            Spacer()

            HStack(spacing: 6) {
                Image(systemName: "photo").font(.caption2).foregroundColor(.secondary)
                Slider(value: $thumbSize, in: 80...260).frame(width: 85).controlSize(.mini)
                Picker("Rating", selection: $minRatingFilter) {
                    Text("All Ratings").tag(0); Text("★ or better").tag(1); Text("★★ or better").tag(2); Text("★★★ or better").tag(3); Text("★★★★ or better").tag(4); Text("★★★★★").tag(5)
                }.pickerStyle(.menu).frame(width: 110).controlSize(.small)
            }
        }
        .padding(.horizontal, 10).padding(.vertical, 5).background(appearanceMode == 2 ? Color(nsColor: .windowBackgroundColor) : Color(white: 0.14))
        .overlay(Rectangle().fill(Color.white.opacity(0.12)).frame(height: 1), alignment: .top)
        .overlay(Rectangle().fill(Color.white.opacity(0.12)).frame(height: 1), alignment: .bottom)
    }
    var apertureFilmstripView: some View {
        ScrollViewReader { proxy in
            ScrollView(.horizontal, showsIndicators: true) {
                LazyHStack(spacing: 6) {
                    ForEach(displayedGridAssets, id: \.localIdentifier) { asset in
                        let isSel = (store.selectedAsset?.localIdentifier == asset.localIdentifier)
                        VStack(spacing: 3) {
                            Group {
                                if isSel, let liveImg = store.previewImage {
                                    Image(nsImage: liveImg)
                                        .resizable()
                                        .scaledToFit()
                                        .cornerRadius(5)
                                } else if let editedImg = store.editedThumbnails[asset.localIdentifier] {
                                    Image(nsImage: editedImg)
                                        .resizable()
                                        .scaledToFit()
                                        .cornerRadius(5)
                                } else {
                                    ThumbnailView(asset: asset).equatable()
                                }
                            }
                            .frame(width: 108, height: 74)
                            .background(Color.black.opacity(0.35))
                            .clipShape(RoundedRectangle(cornerRadius: 4))
                            .overlay(RoundedRectangle(cornerRadius: 4).stroke(isSel ? Color.orange : Color.white.opacity(0.18), lineWidth: isSel ? 3 : 1))
                            // Photos-style badges drawn ON the thumbnail: a heart for a favourite and
                            // stars for a rating, bottom-leading, over a dark scrim so they read on any
                            // photo. No filename, and no row under the image, so the cell is the photo.
                            .overlay(alignment: .bottomLeading) {
                                let r = isSel ? store.recipe.rating : (store.assetRatingsCache[asset.localIdentifier] ?? 0)
                                if asset.isFavorite || r > 0 {
                                    HStack(spacing: 2) {
                                        if asset.isFavorite {
                                            Image(systemName: "heart.fill")
                                                .font(.system(size: 8, weight: .bold))
                                                .foregroundColor(.white)
                                        }
                                        if r > 0 {
                                            Text(String(repeating: "\u{2605}", count: r))
                                                .font(.system(size: 7.5, weight: .bold))
                                                .foregroundColor(.white)
                                        }
                                    }
                                    .padding(.horizontal, 3)
                                    .padding(.vertical, 1.5)
                                    .background(Capsule().fill(Color.black.opacity(0.55)))
                                    .padding(3)
                                }
                            }
                        }
                        .padding(4)
                        .background(RoundedRectangle(cornerRadius: 6).fill(isSel ? Color.orange.opacity(0.24) : Color.clear))
                        .contentShape(Rectangle())
                        .id(asset.localIdentifier)
                        .onTapGesture {
                            store.isAllSelected = false
                            store.selectedAssetIDs = [asset.localIdentifier]
                            store.selectAsset(asset)
                        }
                    }
                }.padding(.horizontal, 10).padding(.vertical, 6)
            }.frame(height: 112).background(appearanceMode == 2 ? Color(nsColor: .controlBackgroundColor) : Color(white: 0.09))
        .onChange(of: store.selectedAsset?.localIdentifier) { _, newID in if let id = newID { withAnimation(.easeInOut(duration: 0.2)) { proxy.scrollTo(id, anchor: .center) } } }
        }
    }
    var apertureBottomStrip: some View {
        HStack(spacing: 12) {
            HStack(spacing: 5) {
                Image(systemName: "externaldrive.badge.checkmark").foregroundColor(.green).font(.caption)
                Text("Library: \(ApplePhotosKeywordReader.libraryDisplayName())").font(.system(size: 10.5, weight: .medium)).foregroundColor(.secondary)
            }
            Spacer()
            HStack(spacing: 6) {
                Button(action: { store.toggleReject() }) { Image(systemName: store.recipe.isRejected ? "xmark.circle.fill" : "xmark.circle").foregroundColor(store.recipe.isRejected ? .red : .secondary) }.buttonStyle(.plain).help("Reject (9)")
                Button(action: { store.setRating(max(0, store.recipe.rating - 1)) }) { Image(systemName: "minus.circle").foregroundColor(.secondary) }.buttonStyle(.plain).help("Decrease Rating")
                ForEach(1...5, id: \.self) { star in
                    Button(action: { store.setRating(store.recipe.rating == star ? 0 : star) }) { Image(systemName: store.recipe.rating >= star ? "star.fill" : "star").font(.system(size: 12)).foregroundColor(store.recipe.rating >= star ? .orange : .secondary) }.buttonStyle(.plain).help("Rate \(star) Star(s)")
                }
                Button(action: { store.setRating(min(5, store.recipe.rating + 1)) }) { Image(systemName: "plus.circle").foregroundColor(.secondary) }.buttonStyle(.plain).help("Increase Rating")
                Divider().frame(height: 12).padding(.horizontal, 4)
                Button(action: { store.toggleFavorite() }) { Image(systemName: (store.selectedAsset != nil && store.isAssetFavorite(store.selectedAsset!)) ? "heart.circle.fill" : "heart.circle").font(.system(size: 13)).foregroundColor((store.selectedAsset != nil && store.isAssetFavorite(store.selectedAsset!)) ? .red : .secondary) }.buttonStyle(.plain).help("Favorite (.)")
            }
            Spacer()
            HStack(spacing: 8) {
                if let dp = store.dustProgress {
                    ProgressView(value: dp, total: 1.0)
                        .progressViewStyle(.linear)
                        .frame(width: 110)
                        .tint(.orange)
                    Text("\(Int((dp * 100).rounded()))%")
                        .font(.system(size: 10.5, weight: .bold).monospacedDigit())
                        .foregroundColor(.orange)
                } else if store.isSaving {
                    ProgressView().controlSize(.mini)
                }
                Text(store.statusText).font(.system(size: 10.5).monospacedDigit()).foregroundColor(.secondary).lineLimit(1)
                Button(action: { showPerfCoachPopover.toggle() }) {
                    HStack(spacing: 4) {
                        Circle().fill(stats.lastRenderMs <= 16.7 ? Color.green : (stats.lastRenderMs <= 35 ? Color.orange : Color.red)).frame(width: 6, height: 6)
                        Text(stats.lastRenderMs > 0 ? String(format: "%d fps · %.1fms", stats.liveDragFPS, stats.lastRenderMs) : "Coach")
                            .font(.system(size: 10, weight: .semibold).monospacedDigit())
                    }
                    .padding(.horizontal, 7).padding(.vertical, 2.5)
                    .background(Color.white.opacity(0.08), in: Capsule())
                }
                .buttonStyle(.plain)
                .popover(isPresented: $showPerfCoachPopover, arrowEdge: .top) {
                    VStack(alignment: .leading, spacing: 8) {
                        HStack {
                            Label("Performance Coach", systemImage: "gauge.with.dots.needle.67percent").font(.headline).foregroundColor(.orange)
                            Spacer()
                            Text("\(store.liveDragFPS) FPS").font(.caption.bold().monospacedDigit()).foregroundColor(.green)
                        }
                        Text(store.perfCoachTip).font(.caption).foregroundColor(.primary)
                        Divider()
                        HStack(spacing: 8) {
                            Text("Caches: \(store.spotHealCache.count) Spot · \(store.cleanUpCache.count) AI").font(.caption2).foregroundColor(.secondary)
                            Spacer()
                            if store.superResScale > 1 {
                                Button("1x Preview") { store.superResScale = 1; store.renderPreview() }.controlSize(.mini).tint(.orange)
                            }
                        }
                    }.padding(12).frame(width: 320)
                }
            }
        }.padding(.horizontal, 12).padding(.vertical, 5).background(appearanceMode == 2 ? Color(nsColor: .windowBackgroundColor) : Color(white: 0.11)).overlay(Rectangle().fill(Color.primary.opacity(0.12)).frame(height: 1), alignment: .top)
    }
    func makeSpotVisualizeImage(from nsImg: NSImage) -> NSImage {
        guard let srcCG = nsImg.cgImage(forProposedRect: nil, context: nil, hints: nil) else { return nsImg }
        let ci = CIImage(cgImage: srcCG)
        let gray = ci.applyingFilter("CIColorControls", parameters: [kCIInputSaturationKey: 0.0])
        let lap = gray.applyingFilter("CIConvolution3X3", parameters: [
            "inputWeights": CIVector(values: [-1, -1, -1, -1, 8, -1, -1, -1, -1], count: 9),
            "inputBias": 0.0
        ])
        let boosted = lap.applyingFilter("CIColorControls", parameters: [kCIInputContrastKey: 6.5, kCIInputBrightnessKey: 0.05])
        let ctx = store.ciContext
        guard let cg = ctx.createCGImage(boosted, from: boosted.extent) else { return nsImg }
        return NSImage(cgImage: cg, size: nsImg.size)
    }

    func stepPhoto(_ d: Int) {
        let list = displayedGridAssets
        guard let cur = store.selectedAsset, let idx = list.firstIndex(where: { $0.localIdentifier == cur.localIdentifier }) else { return }
        let n = idx + d
        if n >= 0 && n < list.count { store.isAllSelected = false; store.selectedAssetIDs = [list[n].localIdentifier]; store.selectAsset(list[n]) }
    }
    func toggleFullScreen() {
        isFullScreen.toggle()
        if let w = NSApp.keyWindow, w.styleMask.contains(.fullScreen) != isFullScreen { w.toggleFullScreen(nil) }
    }
}

@main
struct ApertureStudioApp: App {
    @StateObject private var store = LibraryStore()
    var body: some Scene {
        WindowGroup("", content: { ContentView(store: store).frame(minWidth: 1150, minHeight: 740) })
            .windowToolbarStyle(.unified(showsTitle: false))
            .commands {
                CommandGroup(after: .appInfo) {
                    Button("Open-Source Licenses...") { NotificationCenter.default.post(name: NSNotification.Name("MenuAction"), object: "showLicenses") }
                }
                // FILE MENU (Apple Photos layout)
                CommandGroup(replacing: .newItem) {
                    Button("New Album") { NotificationCenter.default.post(name: NSNotification.Name("CreateItem"), object: 2) }.keyboardShortcut("n", modifiers: .command)
                    Button("New Folder") { NotificationCenter.default.post(name: NSNotification.Name("CreateItem"), object: 1) }.keyboardShortcut("n", modifiers: [.command, .shift])
                    Button("New Smart Album...") { NotificationCenter.default.post(name: NSNotification.Name("CreateItem"), object: 3) }.keyboardShortcut("n", modifiers: [.command, .option])
                }
                CommandGroup(after: .importExport) {
                    Button("Import...") { store.importFilesFromPanel() }.keyboardShortcut("i", modifiers: [.command, .shift])
                    Button("Save to Apple Photos") { NotificationCenter.default.post(name: NSNotification.Name("MenuAction"), object: "saveNow") }.keyboardShortcut("s", modifiers: .command)
                    Button("Export as JPG / TIFF / PNG...") { NotificationCenter.default.post(name: NSNotification.Name("MenuAction"), object: "exportFormatted") }.keyboardShortcut("e", modifiers: .command)
                    Button("Export Unmodified Originals...") { store.exportUnmodifiedOriginals() }.keyboardShortcut("e", modifiers: [.command, .shift])
                    Button("Share Selected...") { store.shareSelectedAssets() }.keyboardShortcut("s", modifiers: [.command, .option])
                }
                CommandGroup(replacing: .pasteboard) {
                    Button("Cut") { NSApp.sendAction(#selector(NSText.cut(_:)), to: nil, from: nil) }.keyboardShortcut("x", modifiers: .command)
                    Button("Copy") { NSApp.sendAction(#selector(NSText.copy(_:)), to: nil, from: nil) }.keyboardShortcut("c", modifiers: .command)
                    Button("Paste") { NSApp.sendAction(#selector(NSText.paste(_:)), to: nil, from: nil) }.keyboardShortcut("v", modifiers: .command)
                    Divider()
                    Button("Select All") { NotificationCenter.default.post(name: NSNotification.Name("MenuAction"), object: "selectAll") }.keyboardShortcut("a", modifiers: .command)
                    Button("Deselect All") { NotificationCenter.default.post(name: NSNotification.Name("MenuAction"), object: "deselectAll") }.keyboardShortcut("a", modifiers: [.command, .shift])
                    Divider()
                    Button("Duplicate Version") { NotificationCenter.default.post(name: NSNotification.Name("MenuAction"), object: "dupVersion") }.keyboardShortcut("d", modifiers: [.command, .shift])
                    Button("New Version from Master") { NotificationCenter.default.post(name: NSNotification.Name("MenuAction"), object: "newVersionMaster") }.keyboardShortcut("v", modifiers: [.command, .option])
                    Button("Delete Current Version") { NotificationCenter.default.post(name: NSNotification.Name("MenuAction"), object: "deleteVersion") }.keyboardShortcut("d", modifiers: [.command, .option])
                    Divider()
                    Button("Visual Look Up") { NotificationCenter.default.post(name: NSNotification.Name("MenuAction"), object: "visualLookUp") }.keyboardShortcut("l", modifiers: [.command, .option])
                    Button("Flip Horizontal") { NotificationCenter.default.post(name: NSNotification.Name("MenuAction"), object: "flipHorizontal") }.keyboardShortcut("h", modifiers: [.command, .option])
                    Button("Import 3D LUT...") { NotificationCenter.default.post(name: NSNotification.Name("MenuAction"), object: "importLUT") }.keyboardShortcut("l", modifiers: [.command, .shift])
                    Divider()
                    Button("Keyword Manager...") { NotificationCenter.default.post(name: NSNotification.Name("MenuAction"), object: "keywordManager") }.keyboardShortcut("k", modifiers: .command)
                    Button("Rename Photo(s)...") { NotificationCenter.default.post(name: NSNotification.Name("MenuAction"), object: "renameSelected") }.keyboardShortcut(.return, modifiers: .command)
                    Divider()
                    Button("Copy Adjustments") { store.liftedRecipe = store.recipe; store.statusText = "Copied adjustments!" }.keyboardShortcut("c", modifiers: [.command, .shift])
                    Button("Paste Adjustments") { store.stampToSelectedAssets() }.keyboardShortcut("v", modifiers: [.command, .shift])
                    Divider()
                    Button("Hide / Unhide in Apple Photos") { store.toggleHiddenInApplePhotos() }.keyboardShortcut("h", modifiers: .command)
                    Button("Delete Selected Photos") { store.deleteSelectedAssets() }.keyboardShortcut(.delete, modifiers: [])
                    Button("Delete in Apple Photos...") { store.deleteSelectedInApplePhotos() }.keyboardShortcut(.delete, modifiers: [.command, .option])
                }
                CommandMenu("Stacks") {
                    Button("Stack Selected") { store.stackSelectedAssets() }.keyboardShortcut("k", modifiers: .command)
                    Button("Unstack") { store.unstackSelectedAssets() }.keyboardShortcut("k", modifiers: [.command, .shift])
                    Button("ML Auto-Stack Similar & Pick Best") { store.autoStackSimilarWithML() }.keyboardShortcut("k", modifiers: [.command, .option])
                    Button("Expand / Collapse Stack") { if let id = store.selectedAsset?.localIdentifier, let st = store.stackForAsset(id) { store.toggleStackCollapsed(st.id) } }.keyboardShortcut("'", modifiers: .option)
                    Button("Promote to Stack Pick") { if let id = store.selectedAsset?.localIdentifier { store.promoteToStackPick(id) } }.keyboardShortcut("\\", modifiers: .command)
                    Divider()
                    Button("Stitch Panorama...") { store.openPanoramaPreview() }.keyboardShortcut("p", modifiers: [.command, .control])
                    Button(L("Merge HDR Exposures...")) { NotificationCenter.default.post(name: NSNotification.Name("MenuAction"), object: "mergeHDR") }.keyboardShortcut("h", modifiers: [.command, .control])
                    Button("Focus Stack...") { store.openFocusStackPreview() }.keyboardShortcut("s", modifiers: [.command, .control])
                }
                CommandMenu("Image") {
                    Button("Auto Enhance") { store.autoEnhance() }.keyboardShortcut("u", modifiers: .command)
                    Button("AI Subject Mask (Vision)") { if store.selectedAsset != nil { store.addAIMask(type: .subject) } }.keyboardShortcut("m", modifiers: [.command, .shift])
                    Button("Smart Saliency Auto-Crop (Vision)") { if store.selectedAsset != nil { store.smartAutoCropWithSaliency() } }.keyboardShortcut("c", modifiers: [.command, .option])
                    Button("Auto-Straighten Horizon (Vision)") { store.autoStraightenHorizon() }.keyboardShortcut("l", modifiers: [.command, .option])
                    Button("Extract Live Text (OCR)") { store.extractLiveTextFromSelectedAsset { _ in } }.keyboardShortcut("t", modifiers: [.command, .shift])
                    Button("Favorite") { store.toggleFavorite() }.keyboardShortcut(".", modifiers: [])
                    Divider()
                    Button("Rotate Counterclockwise") { store.rotate90CCW() }.keyboardShortcut("r", modifiers: .command)
                    Button("Rotate Clockwise") { store.rotate90CW() }.keyboardShortcut("r", modifiers: [.command, .option])
                    Divider()
                    Button("Run AI RAW Denoise") { store.runRawForgeDenoise() }.keyboardShortcut("d", modifiers: [.command, .shift])
                    Button("Spot Healing Brush") { store.activeBrushTool = (store.activeBrushTool == 1 ? 0 : 1) }.keyboardShortcut("x", modifiers: [])
                    Button("Adjustment Brush") { store.activeBrushTool = (store.activeBrushTool == 2 ? 0 : 2) }.keyboardShortcut("b", modifiers: [])
                    Button("Show / Hide AI Mask Overlay") { if !store.recipe.aiMasks.isEmpty { if store.selectedMaskID == nil { store.selectedMaskID = store.recipe.aiMasks.first?.id }; store.showMaskOverlay.toggle(); store.renderPreview() } }.keyboardShortcut("m", modifiers: []).disabled(store.recipe.aiMasks.isEmpty)
                    Button("Dodge Brush (+)") { NotificationCenter.default.post(name: NSNotification.Name("MenuAction"), object: "dodgeTool") }.keyboardShortcut("o", modifiers: [])
                    Button("Burn Brush (-)") { NotificationCenter.default.post(name: NSNotification.Name("MenuAction"), object: "burnTool") }.keyboardShortcut("o", modifiers: .shift)
                    Button("Decrease Brush Size") { store.brushRadius = max(0.005, store.brushRadius - 0.01) }.keyboardShortcut("[", modifiers: [])
                    Button("Increase Brush Size") { store.brushRadius = min(0.30, store.brushRadius + 0.01) }.keyboardShortcut("]", modifiers: [])
                    Divider()
                    Button("Rate 1 Star") { store.setRating(1) }.keyboardShortcut(KeyEquivalent(Character("1")), modifiers: [])
                    Button("Rate 2 Stars") { store.setRating(2) }.keyboardShortcut(KeyEquivalent(Character("2")), modifiers: [])
                    Button("Rate 3 Stars") { store.setRating(3) }.keyboardShortcut(KeyEquivalent(Character("3")), modifiers: [])
                    Button("Rate 4 Stars") { store.setRating(4) }.keyboardShortcut(KeyEquivalent(Character("4")), modifiers: [])
                    Button("Rate 5 Stars") { store.setRating(5) }.keyboardShortcut(KeyEquivalent(Character("5")), modifiers: [])
                    Button("Clear Rating") { store.setRating(0) }.keyboardShortcut("0", modifiers: [])

                    Button("Reject Photo (✕)") { store.toggleReject() }.keyboardShortcut("9", modifiers: [])
                    Divider()
                    Button("Revert to Original") { store.revertToOriginal() }.keyboardShortcut("r", modifiers: [.command, .control])
                    Button("Revert to Original in Apple Photos") { store.revertSelectedToOriginalInApplePhotos() }.keyboardShortcut("r", modifiers: [.command, .option, .shift])
                }
                CommandMenu("View") {
                    Button("Library (Grid)") { NotificationCenter.default.post(name: NSNotification.Name("MenuAction"), object: "tab0") }.keyboardShortcut("1", modifiers: .command)
                    Button("Places Map") { NotificationCenter.default.post(name: NSNotification.Name("MenuAction"), object: "tab1") }.keyboardShortcut("2", modifiers: .command)
                    Button("Toggle Viewer / Grid") { NotificationCenter.default.post(name: NSNotification.Name("MenuAction"), object: "editView") }.keyboardShortcut("e", modifiers: [])
                    Divider()
                    Button("Show / Hide Before") { NotificationCenter.default.post(name: NSNotification.Name("MenuAction"), object: "toggleBefore") }.keyboardShortcut("m", modifiers: [])
                    Button("Split Compare Curtain") { NotificationCenter.default.post(name: NSNotification.Name("MenuAction"), object: "toggleSplit") }.keyboardShortcut("\\", modifiers: [])
                    Button("Photo Commander Circular Loupe") { NotificationCenter.default.post(name: NSNotification.Name("MenuAction"), object: "apertureLoupe") }.keyboardShortcut("l", modifiers: [])
                    Button("100% Full-Canvas Zoom") { NotificationCenter.default.post(name: NSNotification.Name("MenuAction"), object: "toggleLoupe") }.keyboardShortcut("z", modifiers: [])
                    Button("Show / Hide HUD") { NotificationCenter.default.post(name: NSNotification.Name("MenuAction"), object: "toggleHUD") }.keyboardShortcut("h", modifiers: [])
                    Divider()
                    Button("Previous Photo") { NotificationCenter.default.post(name: NSNotification.Name("MenuAction"), object: "prevPhoto") }.keyboardShortcut(.leftArrow, modifiers: [])
                    Button("Next Photo") { NotificationCenter.default.post(name: NSNotification.Name("MenuAction"), object: "nextPhoto") }.keyboardShortcut(.rightArrow, modifiers: [])
                    Divider()
                    Button("Toggle Full Screen") { NotificationCenter.default.post(name: NSNotification.Name("MenuAction"), object: "toggleFS") }.keyboardShortcut("f", modifiers: [.command, .control])
                    Button("Customize Toolbar...") { if let w = NSApp.keyWindow ?? NSApp.mainWindow { w.runToolbarCustomizationPalette(nil) } }
                    Button("Keyboard Shortcuts Cheatsheet") { NotificationCenter.default.post(name: NSNotification.Name("MenuAction"), object: "showShortcuts") }.keyboardShortcut("/", modifiers: .command)
                    Button("Welcome Screen") { NotificationCenter.default.post(name: NSNotification.Name("ShowWelcome"), object: nil) }
                    Button("Open-Source Licenses & Legal Notices...") { NotificationCenter.default.post(name: NSNotification.Name("MenuAction"), object: "showLicenses") }
                }
                }
            
        Settings {
            ApertureSettingsView(store: store)
        }
}
}

struct ApertureSettingsView: View {
    @AppStorage("inspectorSide") private var inspectorSide: String = "left"
    @ObservedObject var store: LibraryStore
    @AppStorage("appearanceMode") private var appearanceMode: Int = 0
    @AppStorage("pcAdjustmentFontSize") private var adjFontSize: Double = 10
    @State private var cacheCount: Int = 0

    var body: some View {
        TabView {
            Form {
                Picker("Inspector & Edit bar position:", selection: $inspectorSide) {
                    Text("Left Side (Classic Apple Aperture)").tag("left")
                    Text("Right side (Capture One / Lightroom)").tag("right")
                }
                .pickerStyle(.radioGroup)
                Text("Skifter placeringen af den samlede Projects-, Info- og Adjustments-inspector.")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }
            .padding(20)
            .tabItem {
                Label("Layout", systemImage: "sidebar.left")
            }

            Form {
                Toggle("Auto-Save Edits to Apple Photos", isOn: $store.autoSaveEnabled)
                Text("Automatically saves adjustments in the background when editing or switching photos.")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }
            .padding(20)
            .tabItem {
                Label("General", systemImage: "gearshape")
            }

            Form {
                Picker("Appearance:", selection: $appearanceMode) {
                    Text("System").tag(0)
                    Text("Dark Mode").tag(1)
                    Text("Light Mode").tag(2)
                }
                .pickerStyle(.radioGroup)
                .onChange(of: appearanceMode) { _, newValue in
                    switch newValue {
                    case 1: NSApp.appearance = NSAppearance(named: .darkAqua)
                    case 2: NSApp.appearance = NSAppearance(named: .aqua)
                    default: NSApp.appearance = nil
                    }
                }
                Divider()
                Picker("Adjustment Panel Font Size:", selection: $adjFontSize) {
                    Text("6 pt").tag(6.0)
                    Text("8 pt").tag(8.0)
                    Text("10 pt").tag(10.0)
                    Text("12 pt").tag(12.0)
                }
                .pickerStyle(.segmented)
                Text("Changes the font size in all adjustment cards and sliders in the sidebar.")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }
            .padding(20)
            .tabItem {
                Label("Appearance", systemImage: "paintbrush")
            }

            Form {
                LabeledContent("Clean Up AI Engine:") {
                    Text("LaMa (big-lama.pt)")
                        .foregroundStyle(.secondary)
                }
                LabeledContent("Cached Inpaint Results:") {
                    Text("\(cacheCount) cached")
                        .monospacedDigit()
                }
                Button("Clear Clean Up AI Cache") {
                    store.cleanUpCache.removeAll()
                    cacheCount = store.cleanUpCache.count
                }
                .disabled(cacheCount == 0)
            }
            .padding(20)
            .tabItem {
                Label("Editing & AI", systemImage: "wand.and.stars")
            }
        }
        .frame(width: 450, height: 220)
        .onAppear {
            cacheCount = store.cleanUpCache.count
        }
    }
}

struct EyedropperCursorView: NSViewRepresentable {
    let usePinCursor: Bool
    var onPick: ((CGPoint, Bool) -> Void)? = nil

    func makeNSView(context: Context) -> CursorNSView {
        let v = CursorNSView(usePinCursor: usePinCursor)
        v.onPick = onPick
        return v
    }

    func updateNSView(_ nsView: CursorNSView, context: Context) {
        nsView.onPick = onPick
        if nsView.usePinCursor != usePinCursor {
            nsView.usePinCursor = usePinCursor
            nsView.window?.invalidateCursorRects(for: nsView)
        }
    }

    final class CursorNSView: NSView {
        var usePinCursor: Bool
        var onPick: ((CGPoint, Bool) -> Void)?
        private var trackingArea: NSTrackingArea?

        init(usePinCursor: Bool) {
            self.usePinCursor = usePinCursor
            super.init(frame: .zero)
            self.wantsLayer = true
            self.layer?.backgroundColor = NSColor(white: 0.0, alpha: 0.002).cgColor
        }
        required init?(coder: NSCoder) { fatalError() }

        override var isFlipped: Bool { true }
        override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }

        private func buildCursor() -> NSCursor {
            let symbolName = usePinCursor ? "eyedropper.halffull" : "hand.point.up.left.fill"
            let cfg = NSImage.SymbolConfiguration(pointSize: 22, weight: .bold)
            if let img = NSImage(systemSymbolName: symbolName, accessibilityDescription: nil)?.withSymbolConfiguration(cfg) {
                let sz = NSSize(width: img.size.width + 4, height: img.size.height + 4)
                let tinted = NSImage(size: sz, flipped: false) { rect in
                    let drawRect = rect.insetBy(dx: 2, dy: 2)
                    img.draw(in: drawRect)
                    NSColor.systemYellow.set()
                    rect.fill(using: .sourceAtop)
                    return true
                }
                let hotSpot = usePinCursor ? NSPoint(x: 3, y: sz.height - 3) : NSPoint(x: 7, y: 3)
                return NSCursor(image: tinted, hotSpot: hotSpot)
            }
            return .crosshair
        }

        override func updateTrackingAreas() {
            super.updateTrackingAreas()
            if let ta = trackingArea { removeTrackingArea(ta) }
            let ta = NSTrackingArea(rect: bounds, options: [.cursorUpdate, .mouseEnteredAndExited, .mouseMoved, .activeAlways, .inVisibleRect], owner: self, userInfo: nil)
            addTrackingArea(ta)
            trackingArea = ta
        }

        override func mouseEntered(with event: NSEvent) { buildCursor().set() }
        override func cursorUpdate(with event: NSEvent) { buildCursor().set() }
        override func mouseMoved(with event: NSEvent) { buildCursor().set() }

        private func normPoint(for event: NSEvent) -> CGPoint {
            let pt = convert(event.locationInWindow, from: nil)
            let w = max(1.0, bounds.width)
            let h = max(1.0, bounds.height)
            return CGPoint(x: max(0.0, min(1.0, pt.x / w)), y: max(0.0, min(1.0, pt.y / h)))
        }

        override func mouseDown(with event: NSEvent) {
            buildCursor().set()
            onPick?(normPoint(for: event), true)
        }

        override func mouseDragged(with event: NSEvent) {
            buildCursor().set()
            onPick?(normPoint(for: event), true)
        }

        override func mouseUp(with event: NSEvent) {
            onPick?(normPoint(for: event), false)
            NSCursor.arrow.set()
        }

        override func resetCursorRects() {
            addCursorRect(bounds, cursor: buildCursor())
        }
    }
}

struct RenameItem: Identifiable { let id: String }
struct DeleteItem: Identifiable { let id: String; let title: String; let isFolder: Bool }

struct ApertureSearchField: View {
    @Binding var committedQuery: String
    let isIndexing: Bool
    let indexedCount: Int
    let totalCount: Int
    @State private var draft = ""
    @State private var task: Task<Void, Never>? = nil
    @FocusState private var focused: Bool
    var body: some View {
        HStack(spacing: 5) {
            Image(systemName: "magnifyingglass").font(.caption2).foregroundColor(focused ? .orange : .secondary)
            TextField("Search Heste, Places, People, RAW...", text: $draft)
                .textFieldStyle(.plain)
                .font(.system(size: 11.5))
                .frame(width: 205)
                .focused($focused)
                .onSubmit { task?.cancel(); committedQuery = draft }
                .onChange(of: draft) { _, val in
                    task?.cancel()
                    if val.trimmingCharacters(in: .whitespaces).isEmpty { committedQuery = "" } else {
                        task = Task { try? await Task.sleep(nanoseconds: 450_000_000); guard !Task.isCancelled else { return }; committedQuery = val }
                    }
                }
            if !draft.isEmpty {
                Button(action: { draft = ""; committedQuery = "" }) { Image(systemName: "xmark.circle.fill").font(.caption2).foregroundColor(.secondary) }.buttonStyle(.plain)
            }
        }
        .padding(.horizontal, 8).padding(.vertical, 3)
        .background(Color(white: 0.08), in: RoundedRectangle(cornerRadius: 6))
        .overlay(RoundedRectangle(cornerRadius: 6).stroke(focused ? Color.orange : Color.white.opacity(0.18), lineWidth: 1))
        
    }
}

struct SplitCompareCurtain: View {
    let beforeImage: NSImage
    let afterImage: NSImage
    @Binding var position: CGFloat
    let isLoupe: Bool

    var body: some View {
        GeometryReader { geo in
            let w = max(1, geo.size.width)
            let h = max(1, geo.size.height)
            let x = max(16, min(w - 16, position * w))
            ZStack(alignment: .leading) {
                Group {
                    if isLoupe { Image(nsImage: afterImage) }
                    else { Image(nsImage: afterImage).resizable().scaledToFit().frame(width: w, height: h) }
                }
                Group {
                    if isLoupe { Image(nsImage: beforeImage) }
                    else { Image(nsImage: beforeImage).resizable().scaledToFit().frame(width: w, height: h) }
                }
                .mask(
                    HStack(spacing: 0) {
                        Rectangle().frame(width: x, height: h)
                        Spacer(minLength: 0)
                    }
                )

                ZStack {
                    Rectangle().fill(Color.orange).frame(width: 2, height: h).shadow(color: .black.opacity(0.6), radius: 2)
                    Circle().fill(Color.orange).frame(width: 30, height: 30)
                        .overlay(Image(systemName: "arrow.left.and.right").font(.caption.bold()).foregroundColor(.black))
                        .shadow(color: .black.opacity(0.5), radius: 4)
                }
                .position(x: x, y: h * 0.5)
                .contentShape(Rectangle().size(width: 44, height: h))
                .gesture(DragGesture(minimumDistance: 0).onChanged { v in position = max(0.03, min(0.97, v.location.x / w)) })

                VStack {
                    HStack {
                        Text("BEFORE").font(.caption2.bold()).padding(.horizontal, 8).padding(.vertical, 4).background(.ultraThinMaterial, in: Capsule()).foregroundColor(.white)
                        Spacer()
                        Text("AFTER").font(.caption2.bold()).padding(.horizontal, 8).padding(.vertical, 4).background(Color.orange.opacity(0.85), in: Capsule()).foregroundColor(.black)
                    }.padding(12)
                    Spacer()
                }
            }
        }
        .aspectRatio(max(0.1, afterImage.size.width / max(1, afterImage.size.height)), contentMode: isLoupe ? .fill : .fit)
    }
}


struct ApertureVideoPlayerView: NSViewRepresentable {
    let player: AVPlayer
    func makeNSView(context: Context) -> AVPlayerView {
        let v = AVPlayerView()
        v.controlsStyle = .floating
        v.showsFullScreenToggleButton = true
        v.player = player
        return v
    }
    func updateNSView(_ nsView: AVPlayerView, context: Context) {
        if nsView.player !== player { nsView.player = player }
    }
}


struct KeyboardShortcutsHUDView: View {
    @Binding var isPresented: Bool
    let sections: [(String, [(String, String)])] = [
        ("Navigation & View", [("Grid / Places Map", "G / V (⌘1 / ⌘2)"), ("Toggle Edit Viewer", "E"), ("Full Screen", "F  or  ⌃⌘F"), ("Histogram & EXIF HUD", "H  or  I"), ("Photo Commander Loupe / 100% Zoom", "L (`) / Z"), ("Before-After / Split", "M / \\"), ("Prev / Next Photo", "← / →"), ("Search Library", "⌘F")]),
        ("Brushes & Retouch", [("Spot Heal / Adj Brush", "X / B"), ("Dodge (+) / Burn (−)", "O / ⇧O"), ("AI Mask Overlay", "M"), ("Brush Size − / +", "[ / ]"), ("Auto Enhance / Horizon", "⌘U / ⌥⌘L"), ("AI Subject Mask / Auto-Crop", "⇧⌘M / ⌥⌘C"), ("AI RAW Denoise", "⇧⌘D"), ("Rotate Left / Right", "⌘R / ⌥⌘R")]),
        ("Merge, Stacks & Metadata", [("Panorama / Focus Stack", "⌃⌘P / ⌃⌘S"), ("Stack / Unstack / ML Stack", "⌘K / ⇧⌘K / ⌥⌘K"), ("Collapse / Promote Pick", "⌥' / ⌘\\"), ("Rename Photo(s)", "⌘↩"), ("Live Text OCR", "⇧⌘T"), ("Copy / Paste Adjustments", "⇧⌘C / ⇧⌘V"), ("Rate / Reject / Fav", "1–5, 0 / 9 / .")]),
        ("File & Apple Photos", [("New Album / Folder / Smart", "⌘N / ⇧⌘N / ⌥⌘N"), ("Import / Save / Export / Share", "⇧⌘I / ⌘S / ⌘E / ⌥⌘S"), ("Hide / Unhide Photos", "⌘H"), ("Revert (App / Photos)", "⌃⌘R / ⌥⇧⌘R"), ("Delete (App / Photos)", "⌫ / ⌥⌘⌫"), ("Inspector Tabs", "⌃1 / ⌃2 / ⌃3")])
    ]
    var body: some View {
        ZStack {
            Color.black.opacity(0.6).ignoresSafeArea().onTapGesture { isPresented = false }
            VStack(alignment: .leading, spacing: 14) {
                HStack {
                    Label("Photo Commander Keyboard Shortcuts", systemImage: "keyboard").font(.headline).foregroundColor(.orange)
                    Spacer()
                    Button(action: { isPresented = false }) { Image(systemName: "xmark.circle.fill").font(.title3).foregroundColor(.secondary) }.buttonStyle(.plain).keyboardShortcut(.cancelAction)
                }
                Divider()
                LazyVGrid(columns: [GridItem(.flexible(), alignment: .top), GridItem(.flexible(), alignment: .top)], spacing: 14) {
                    ForEach(sections, id: \.0) { title, items in
                        VStack(alignment: .leading, spacing: 6) {
                            Text(title).font(.caption.bold()).foregroundColor(.orange)
                            ForEach(items, id: \.0) { label, key in
                                HStack {
                                    Text(label).font(.caption).foregroundColor(.primary)
                                    Spacer()
                                    Text(key).font(.system(size: 10.5, weight: .semibold).monospacedDigit()).padding(.horizontal, 6).padding(.vertical, 2).background(Color.white.opacity(0.1), in: RoundedRectangle(cornerRadius: 4)).foregroundColor(.orange)
                                }
                            }
                        }.padding(10).background(Color.white.opacity(0.04), in: RoundedRectangle(cornerRadius: 8))
                    }
                }
            }.padding(20).frame(width: 680).background(Color(white: 0.13), in: RoundedRectangle(cornerRadius: 14)).overlay(RoundedRectangle(cornerRadius: 14).stroke(Color.orange.opacity(0.5), lineWidth: 1.2)).shadow(radius: 30)
        }
    }
}

struct AssetVideoPlayerView: View {
    let asset: PHAsset
    @State private var player: AVPlayer? = nil

    var body: some View {
        ZStack {
            Color.black
            if let player {
                VideoPlayer(player: player)
            } else {
                ProgressView("Loading video...").tint(.white)
            }
        }
        .onAppear { loadVideo() }
        .onDisappear { player?.pause(); player = nil }
        .onChange(of: asset.localIdentifier) { _, _ in loadVideo() }
    }

    private func loadVideo() {
        player?.pause()
        player = nil
        let opts = PHVideoRequestOptions()
        opts.isNetworkAccessAllowed = true
        opts.deliveryMode = .automatic
        PHImageManager.default().requestPlayerItem(forVideo: asset, options: opts) { item, _ in
            guard let item else { return }
            DispatchQueue.main.async {
                let p = AVPlayer(playerItem: item)
                self.player = p
                p.play()
            }
        }
    }
    }

private struct StraightenGridOverlay: View {
    let angle: Double
    let imageSize: CGSize
    var forceVisible: Bool = false
    @State private var isVisible = false
    @State private var hideTask: Task<Void, Never>?

    var body: some View {
        GeometryReader { geo in
            if (isVisible || forceVisible) && imageSize.width > 1 && imageSize.height > 1 {
                let gw = max(1, geo.size.width), gh = max(1, geo.size.height)
                let sc = min(gw / imageSize.width, gh / imageSize.height)
                let w = imageSize.width * sc, h = imageSize.height * sc
                let ox = (gw - w) * 0.5, oy = (gh - h) * 0.5

                ZStack(alignment: .top) {
                    Canvas { ctx, _ in
                        // Fine 9x9 leveling grid
                        var fine = Path()
                        for i in 1..<9 where i % 3 != 0 {
                            let x = ox + w * CGFloat(i) / 9.0
                            fine.move(to: CGPoint(x: x, y: oy))
                            fine.addLine(to: CGPoint(x: x, y: oy + h))
                            let y = oy + h * CGFloat(i) / 9.0
                            fine.move(to: CGPoint(x: ox, y: y))
                            fine.addLine(to: CGPoint(x: ox + w, y: y))
                        }
                        ctx.stroke(fine, with: .color(.white.opacity(0.22)), lineWidth: 0.5)

                        // Major Rule-of-Thirds lines + outer frame
                        var major = Path()
                        major.addRect(CGRect(x: ox, y: oy, width: w, height: h))
                        for i in 1...2 {
                            let x = ox + w * CGFloat(i) / 3.0
                            major.move(to: CGPoint(x: x, y: oy))
                            major.addLine(to: CGPoint(x: x, y: oy + h))
                            let y = oy + h * CGFloat(i) / 3.0
                            major.move(to: CGPoint(x: ox, y: y))
                            major.addLine(to: CGPoint(x: ox + w, y: y))
                        }
                        ctx.stroke(major, with: .color(.white.opacity(0.65)), lineWidth: 1.0)

                        // Center horizon & vertical crosshair
                        let cx = ox + w * 0.5, cy = oy + h * 0.5
                        var cross = Path()
                        cross.move(to: CGPoint(x: cx - 18, y: cy))
                        cross.addLine(to: CGPoint(x: cx + 18, y: cy))
                        cross.move(to: CGPoint(x: cx, y: cy - 18))
                        cross.addLine(to: CGPoint(x: cx, y: cy + 18))
                        ctx.stroke(cross, with: .color(.orange.opacity(0.9)), lineWidth: 1.25)
                    }

                    Text(String(format: "%+.1f°", angle))
                        .font(.system(size: 11, weight: .bold).monospacedDigit())
                        .foregroundColor(.white)
                        .padding(.horizontal, 8)
                        .padding(.vertical, 3)
                        .background(.black.opacity(0.72), in: Capsule())
                        .overlay(Capsule().stroke(.white.opacity(0.25), lineWidth: 0.75))
                        .padding(.top, max(8, oy + 10))
                }
                .transition(.opacity.animation(.easeInOut(duration: 0.15)))
            }
        }
        .allowsHitTesting(false)
        .onReceive(NotificationCenter.default.publisher(for: NSNotification.Name("StraightenGridPulse"))) { note in
            let dragging = (note.object as? Bool) ?? false
            hideTask?.cancel()
            withAnimation(.easeOut(duration: 0.12)) { isVisible = true }
            if !dragging {
                hideTask = Task { @MainActor in
                    try? await Task.sleep(nanoseconds: 550_000_000)
                    guard !Task.isCancelled else { return }
                    withAnimation(.easeIn(duration: 0.22)) { isVisible = false }
                }
            }
        }
    }
}
