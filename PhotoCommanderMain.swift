import SQLite3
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
                    .clipShape(RoundedRectangle(cornerRadius: 4))
                    .overlay(
                        RoundedRectangle(cornerRadius: 4)
                            .stroke(isSelected ? Color.accentColor : Color.clear, lineWidth: isSelected ? 2.5 : 0)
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
                if hovering {
                    VStack {
                        Spacer()
                        HStack {
                            HStack(spacing: 4) {
                                Button {
                                    if let onRotateLeft {
                                        onRotateLeft()
                                    } else if let st = LibraryStore.shared {
                                        if !st.selectedAssetIDs.contains(asset.localIdentifier) { onSingleTap() }
                                        st.rotate90CCW()
                                    }
                                } label: {
                                    Image(systemName: "rotate.left")
                                        .font(.system(size: 10, weight: .semibold))
                                        .foregroundColor(.white)
                                        .frame(width: 22, height: 22)
                                        .background(Circle().fill(Color.black.opacity(0.75)))
                                }
                                .buttonStyle(.plain)
                                .help("Rotate left (⌘R)")

                                Button {
                                    if let onRotateRight {
                                        onRotateRight()
                                    } else if let st = LibraryStore.shared {
                                        if !st.selectedAssetIDs.contains(asset.localIdentifier) { onSingleTap() }
                                        st.rotate90CW()
                                    }
                                } label: {
                                    Image(systemName: "rotate.right")
                                        .font(.system(size: 10, weight: .semibold))
                                        .foregroundColor(.white)
                                        .frame(width: 22, height: 22)
                                        .background(Circle().fill(Color.black.opacity(0.75)))
                                }
                                .buttonStyle(.plain)
                                .help("Rotate right (⌥⌘R)")
                            }
                            Spacer()
                        }
                    }
                    .padding(6)
                    .transition(.opacity.animation(.easeInOut(duration: 0.12)))
                }
            }

        }
        .contentShape(Rectangle())
        .onHover { hovering = $0 }
        .onDrag {
            let st = LibraryStore.shared
            let idList: [String]
            if let st, st.isAllSelected {
                idList = st.assets.map(\.localIdentifier)
            } else if let st, st.selectedAssetIDs.contains(asset.localIdentifier), st.selectedAssetIDs.count > 1 {
                idList = Array(st.selectedAssetIDs)
            } else {
                idList = [asset.localIdentifier]
            }
            st?.draggingAssetIDs = idList
            let ids = idList.joined(separator: ",")
            return NSItemProvider(object: ids as NSString)
        }
        .onTapGesture(count: 2) {
            onDoubleTap()
        }
        .onTapGesture(count: 1) {
            onSingleTap()
        }
    }
}

struct ContentView: View {
    @State private var showExportFormatSheet = false
    @State private var selectedExportFormat: PhotoCommanderExportFormat = .jpeg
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
    @State private var trashPathToUUID: [String: String] = [:]
    @State private var selectedTrashPaths: Set<String> = []
    @State private var lastSelectedTrashPath: String? = nil
    @State private var thumbSize: Double = 130
    @State private var minRatingFilter: Int = 0
    @State private var quickGridFilter: Int = 0
    @State private var showSurveyMode: Bool = false
    @State private var showPerfCoachPopover: Bool = false
    @State private var gridWindowSize: Int = 400
    @State private var showProToolsSheet: Bool = false
    @State private var searchQuery: String = ""
    @State private var debouncedSearchTokens: [String] = []
    @State private var searchDebounceTask: Task<Void, Never>? = nil
    @StateObject private var smartSearch = SmartSearchManager.shared
    @FocusState private var isSearchFocused: Bool
    @State private var showSpiritLevel = false
    @State private var showCropOverlay = false
    @State private var visualizeSpots = false
    @State private var inspectorTab: InspectorTab = .adjustments
    @State private var leftInspectorTab: Int = 0
    @AppStorage("pcWorkflowPanelOrder") private var workflowPanelOrderRaw: String = ""
    @AppStorage("pcHiddenWorkflowPanels") private var hiddenWorkflowPanelsRaw: String = ""
    @State private var showWorkspaceCustomizer: Bool = false
    @State private var showLibraryDoctor: Bool = false
    @State private var showLightTableSheet: Bool = false
    @State private var showBookStudioSheet: Bool = false
    @State private var showSlideshowStudioSheet: Bool = false
    @ObservedObject private var slideshowStore = SlideshowProjectStore.shared
    @State private var activeSavedSlideshow: SavedSlideshowProject? = nil
    @State private var slideshowTargetFolderID: String? = nil
    @State private var slideshowResolvedAssets: [PHAsset] = []
    @State private var renamingSlideshow: SavedSlideshowProject? = nil
    @State private var slideshowRenameDraft: String = "" 
    @State private var customSlideshowTitle: String = "Photo Commander Slideshow"
    @State private var showNewSlideshowPrompt: Bool = false
    @State private var newSlideshowDraft: String = "" 
    @State private var showWebJournalSheet: Bool = false
    @State private var showExportPresetsSheet: Bool = false
    @State private var showAIModelsSheet: Bool = false

    private var activeProjectAssets: [PHAsset] {
        if !store.selectedAssetIDs.isEmpty {
            let picked = store.assets.filter { store.selectedAssetIDs.contains($0.localIdentifier) }
            if !picked.isEmpty { return picked }
        }
        if let sel = store.selectedAsset { return [sel] }
        return store.assets
    }
    @AppStorage("inspectorSide") private var inspectorSide: String = "left"
    @AppStorage("apTabTether") private var showTetherTab: Bool = true
    @State private var showRightInspector: Bool = true
    @AppStorage("leftInspectorWidth") private var leftInspectorWidth: Double = 275
    @State private var leftInspectorDragStartWidth: Double? = nil
    @AppStorage("rightInspectorWidth") private var rightInspectorWidth: Double = 295
    @State private var inspectorDragStartWidth: Double? = nil
    @AppStorage("showDarkroomLeftPanel") private var showDarkroomLeftPanel: Bool = true
    @AppStorage("darkroomLeftWidth") private var darkroomLeftWidth: Double = 265
    @State private var darkroomLeftDragStartWidth: Double? = nil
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
    @State private var showPhotoCommanderLoupe = false
    @State private var showAutoStackSheet = false
    @State private var showHDRMergeSheet = false
    @State private var showPhotoRenameSheet = false
    @State private var photoRenameText = ""
    @State private var autoStackSeconds: Double = 3.0
    @State private var isDraggingBrush = false
    @State private var createSheetMode = 0
    @State private var newItemTitle = ""
    @State private var newSmartCriterion: SmartCriterion = .favorites
    @State private var targetParentFolderID: String? = nil
    @State private var editingSmartAlbumID: String? = nil
    @State private var renameTargetID: String? = nil
    @State private var renameText: String = ""
    @State private var deleteTarget: DeleteItem? = nil
    @State private var hoveredDropID: String? = nil
    @State private var expandedFolderIDs: Set<String> = Set(UserDefaults.standard.stringArray(forKey: "lastExpandedFolderIDs") ?? [])

    private var visibleWorkflowPanels: [String] {
        PCWorkflowPanel.visible(orderRaw: workflowPanelOrderRaw, hiddenRaw: hiddenWorkflowPanelsRaw, showTether: showTetherTab)
    }

    private func selectWorkflowPanel(_ id: String) {
        let idx = visibleWorkflowPanels.firstIndex(of: id) ?? 0
        if leftInspectorTab != idx { leftInspectorTab = idx }
    }

    private func clampWorkflowTab() {
        if leftInspectorTab >= visibleWorkflowPanels.count {
            leftInspectorTab = max(0, visibleWorkflowPanels.count - 1)
        }
    }

    /// Darktable-style 3-column darkroom: Navigator/History | Canvas + Filmstrip | Module groups.
    @ViewBuilder private var darkroomMainView: some View {
        HStack(spacing: 0) {
            if showDarkroomLeftPanel {
                DarkroomLeftPanel(
                    store: store,
                    showLoupe: $showPhotoCommanderLoupe,
                    showBefore: $showBefore,
                    splitCompare: $splitCompare,
                    showFilmstrip: $showFilmstrip,
                    showPanel: $showDarkroomLeftPanel
                )
                .frame(width: CGFloat(darkroomLeftWidth))
                .clipped()
                .layoutPriority(1)

                Rectangle().fill(Color.primary.opacity(0.14)).frame(width: 6)
                    .onHover { inside in if inside { NSCursor.resizeLeftRight.set() } else { NSCursor.arrow.set() } }
                    .gesture(
                        DragGesture(minimumDistance: 1, coordinateSpace: .global)
                            .onChanged { val in
                                let start = darkroomLeftDragStartWidth ?? darkroomLeftWidth
                                if darkroomLeftDragStartWidth == nil { darkroomLeftDragStartWidth = start }
                                let target = min(360, max(170, start + val.translation.width))
                                if abs(target - darkroomLeftWidth) >= 2 { darkroomLeftWidth = target }
                            }
                            .onEnded { _ in darkroomLeftDragStartWidth = nil; NSCursor.arrow.set() }
                    )
            }

            VStack(spacing: 0) {
                apertureCenterControlBar
                Group {
                    if let player = store.videoPlayer, store.selectedAsset?.mediaType == .video {
                        PhotoCommanderVideoPlayerView(player: player)
                    } else if let a = store.selectedAsset, a.mediaType == .video {
                        AssetVideoPlayerView(asset: a)
                    } else {
                        viewerCanvas
                    }
                }.frame(maxWidth: .infinity, maxHeight: .infinity)
                apertureFilmstripView
                apertureBottomStrip
            }
            .frame(minWidth: 0, maxWidth: .infinity, maxHeight: .infinity)
            .clipped()
            .layoutPriority(-1)

            if showRightInspector {
                Rectangle().fill(Color.primary.opacity(0.14)).frame(width: 8)
                    .onHover { inside in if inside { NSCursor.resizeLeftRight.set() } else { NSCursor.arrow.set() } }
                    .gesture(
                        DragGesture(minimumDistance: 1, coordinateSpace: .global)
                            .onChanged { val in
                                let start = inspectorDragStartWidth ?? rightInspectorWidth
                                if inspectorDragStartWidth == nil { inspectorDragStartWidth = start }
                                let target = min(560, max(280, start - val.translation.width))
                                if abs(target - rightInspectorWidth) >= 2 { rightInspectorWidth = target }
                            }
                            .onEnded { _ in inspectorDragStartWidth = nil; NSCursor.arrow.set() }
                    )
                AdjustmentsInspectorView(store: store)
                    .frame(width: CGFloat(max(310, rightInspectorWidth)))
                    .clipped()
                    .layoutPriority(1)
                    .background(Color(red: 0.145, green: 0.148, blue: 0.152))
            }
        }
    }

    @ViewBuilder private var baseMainView: some View {
        HStack(spacing: 0) {
            if columnVisibility != .detailOnly {
                Group {
                    if inspectorSide == "left" {
                        leftPhotoCommanderInspector
                    } else {
                        sidebarView
                    }
                }
                .frame(width: CGFloat(leftInspectorWidth))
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
                            .onEnded { _ in leftInspectorDragStartWidth = nil; NSCursor.arrow.set() }
                    )
            }
            HStack(spacing: 0) {
                VStack(spacing: 0) {
                    if isEditing {

                        Group {
                            if let player = store.videoPlayer, store.selectedAsset?.mediaType == .video {
                                PhotoCommanderVideoPlayerView(player: player)
                            } else if let a = store.selectedAsset, a.mediaType == .video {
                                AssetVideoPlayerView(asset: a)
                            } else {
                                viewerCanvas
                            }
                        }.frame(maxWidth: .infinity, maxHeight: .infinity)
                        apertureFilmstripView
                    } else {
                        gridAndMapView.frame(maxWidth: .infinity, maxHeight: .infinity)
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
                                .onEnded { _ in inspectorDragStartWidth = nil; NSCursor.arrow.set() }
                        )
                    leftPhotoCommanderInspector
                        .frame(width: CGFloat(rightInspectorWidth))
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
            showRightInspector: $showRightInspector, showPhotoCommanderLoupe: $showPhotoCommanderLoupe,
            isLoupeZoom: $isLoupeZoom, showSpiritLevel: $showSpiritLevel, showCropOverlay: $showCropOverlay, showFilmstrip: $showFilmstrip,
            showKeywordManager: $showKeywordManager, showProToolsSheet: $showProToolsSheet,
            showHUD: $showHUD, appearanceMode: $appearanceMode, isFullScreen: $isFullScreen,
            splitCompare: $splitCompare, showBefore: $showBefore,
            toggleFullScreen: toggleFullScreen
        ))
    }

    @ViewBuilder private var mainWorkspace: some View {
        if isEditing { darkroomMainView } else { baseMainView }
    }

    var body: some View {
        applyOverlaysAndHandlers(applySheets(applyFeatureSheets(mainWorkspace)))
    }

    @ViewBuilder private func applyFeatureSheets<V: View>(_ v: V) -> some View {
        v
        .sheet(isPresented: $showProToolsSheet) { ProToolsSheetView(store: store, isPresented: $showProToolsSheet) }
        .onReceive(NotificationCenter.default.publisher(for: Notification.Name("OpenVisualLookUpInspector"))) { _ in
            withAnimation(.easeInOut(duration: 0.16)) {
                columnVisibility = .all
                selectWorkflowPanel("info")
                showRightInspector = true
                inspectorTab = .metadata
            }
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.18) {
                NotificationCenter.default.post(name: Notification.Name("ScrollToVisualLookUp"), object: nil)
            }
        }
        .onReceive(NotificationCenter.default.publisher(for: Notification.Name("OpenAIModelsSheet"))) { _ in showAIModelsSheet = true }
        .sheet(isPresented: $showAIModelsSheet) { VStack(spacing: 0) { GcAIModelsTab(store: store); Divider(); HStack { Spacer(); Button("Done") { showAIModelsSheet = false }.buttonStyle(.borderedProminent).keyboardShortcut(.defaultAction) }.padding(12) }.frame(width: 620, height: 600) }
        .sheet(isPresented: $showLibraryDoctor) {
            PhotoCommanderLibraryDoctorView()
                .environmentObject(store)
                .frame(minWidth: 680, minHeight: 520)
        }
        .sheet(isPresented: $showLightTableSheet) {
            PhotoCommanderLightTableView(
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
            PhotoCommanderBookStudioView(
                store: store,
                assets: activeProjectAssets,
                initialTitle: "Photo Commander Photo Book",
                onClose: { showBookStudioSheet = false }
            )
            .frame(minWidth: 1050, minHeight: 720)
        }

        .alert("Create Slideshow", isPresented: $showNewSlideshowPrompt) {
            TextField("Slideshow name", text: $newSlideshowDraft)
            Button("Create & Play") {
                let clean = newSlideshowDraft.trimmingCharacters(in: .whitespacesAndNewlines)
                let finalTitle = clean.isEmpty ? "Album Slideshow" : clean
                customSlideshowTitle = finalTitle
                let initialAssets = activeProjectAssets
                let proj = SavedSlideshowProject(
                    title: finalTitle,
                    parentFolderID: slideshowTargetFolderID,
                    assetIDs: initialAssets.map(\.localIdentifier)
                )
                if let pid = slideshowTargetFolderID { expandedFolderIDs.insert(pid) }
                slideshowStore.upsert(proj)
                activeSavedSlideshow = proj
                slideshowResolvedAssets = initialAssets
                showSlideshowStudioSheet = true
            }
            Button("Cancel", role: .cancel) {}
        } message: {
            Text("Creates and saves a slideshow in your sidebar from your selected photos (or all photos in the open album).")
        }
        .alert("Rename Slideshow", isPresented: Binding(get: { renamingSlideshow != nil }, set: { if !$0 { renamingSlideshow = nil } })) {
            TextField("Slideshow name", text: $slideshowRenameDraft)
            Button("Save") {
                if let p = renamingSlideshow { slideshowStore.rename(id: p.id, newTitle: slideshowRenameDraft) }
                renamingSlideshow = nil
            }
            Button("Cancel", role: .cancel) { renamingSlideshow = nil }
        }
        .sheet(isPresented: $showWebJournalSheet) {
            PhotoCommanderWebJournalSheet(
                store: store,
                assets: activeProjectAssets,
                initialTitle: "Web Journal",
                onClose: { showWebJournalSheet = false }
            )
            .frame(minWidth: 960, minHeight: 680)
        }
        .sheet(isPresented: $showExportPresetsSheet) {
            PhotoCommanderExportPresetsSheet(
                store: store,
                assets: activeProjectAssets,
                onClose: { showExportPresetsSheet = false }
            )
            .frame(minWidth: 880, minHeight: 620)
        }
        .overlay {
            if showSlideshowStudioSheet {
                let slidesToUse = slideshowResolvedAssets.isEmpty ? activeProjectAssets : slideshowResolvedAssets
                PhotoCommanderSlideshowStudioView(
                    store: store,
                    slides: slidesToUse,
                    showTitle: activeSavedSlideshow?.title ?? customSlideshowTitle,
                    savedProject: activeSavedSlideshow,
                    parentFolderID: slideshowTargetFolderID,
                    onClose: {
                        showSlideshowStudioSheet = false
                        activeSavedSlideshow = nil
                        slideshowResolvedAssets = []
                    }
                )
                .ignoresSafeArea()
                .toolbar(removing: .title)
                .toolbarVisibility(.hidden, for: .windowToolbar)
                .zIndex(90)
            }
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
        .sheet(item: Binding<SidebarModalItem?>(
            get: {
                if let del = deleteTarget { return .delete(del) }
                if let rid = renameTargetID { return .rename(rid) }
                if createSheetMode != 0 { return .create(createSheetMode, targetParentFolderID) }
                return nil
            },
            set: { val in
                if val == nil {
                    deleteTarget = nil
                    renameTargetID = nil
                    createSheetMode = 0
                    editingSmartAlbumID = nil
                }
            }
        )) { modal in
            switch modal {
            case .rename(let rid):
                VStack(alignment: .leading, spacing: 14) {
                    Text("Rename Item").font(.headline)
                    TextField("New name", text: $renameText)
                        .textFieldStyle(.roundedBorder)
                        .onSubmit {
                            store.renameCollection(id: rid, newTitle: renameText)
                            renameTargetID = nil
                        }
                    HStack {
                        Spacer()
                        Button("Cancel") { renameTargetID = nil }
                        Button("Save Name") {
                            store.renameCollection(id: rid, newTitle: renameText)
                            renameTargetID = nil
                        }
                        .buttonStyle(.borderedProminent).tint(.orange)
                        .disabled(renameText.trimmingCharacters(in: .whitespaces).isEmpty)
                    }
                }
                .padding(20)
                .frame(width: 340)
            case .create(let mode, let pid):
                if mode == 3 {
                    ApplePhotosSmartAlbumSheet(
                        store: store,
                        editingID: editingSmartAlbumID,
                        parentFolderID: pid,
                        onClose: {
                            if let pid { expandedFolderIDs.insert(pid) }
                            createSheetMode = 0
                            editingSmartAlbumID = nil
                        }
                    )
                } else {
                    createItemSheetView(mode: mode)
                }
            case .delete(let target):
                VStack(alignment: .leading, spacing: 14) {
                    Label("Delete \"\(target.title)\"?", systemImage: "trash.fill")
                        .font(.headline)
                        .foregroundColor(.red)
                    Text(target.isFolder
                         ? "This removes the folder from your library. Your photos stay safely in All Photos."
                         : "This removes the album. Your photos stay safely in All Photos.")
                        .font(.caption)
                        .foregroundColor(.secondary)
                    HStack {
                        Spacer()
                        Button("Cancel") { deleteTarget = nil }
                            .keyboardShortcut(.cancelAction)
                        Button("Delete") {
                            let targetID = target.id
                            deleteTarget = nil
                            DispatchQueue.main.async {
                                store.deleteCollection(id: targetID)
                            }
                        }
                        .buttonStyle(.borderedProminent)
                        .tint(.red)
                    }
                }
                .padding(20)
                .frame(width: 360)
            }
        }
    }

    @ViewBuilder private func applyOverlaysAndHandlers<V: View>(_ v: V) -> some View {
        v
        .onChange(of: store.assets.count) { _, _ in
            let sidecarDir = SidecarFileStore.dir
            smartSearch.startFullLibraryIndexing(sidecarDir: sidecarDir)
            store.refreshFilteredGridAssets(ratingFilter: minRatingFilter)
            if let selID = store.selectedAsset?.localIdentifier,
               let idx = gridSource.firstIndex(where: { $0.localIdentifier == selID }) {
                gridWindowSize = max(gridWindowSize, idx + 200)
            } else {
                gridWindowSize = max(gridWindowSize, 400)
            }
        }
        .onChange(of: searchQuery) { _, newVal in handleSearchQueryChange(newVal) }
        .onChange(of: minRatingFilter) { _, newVal in store.refreshFilteredGridAssets(ratingFilter: newVal) }
        .onChange(of: store.photoStacks.count) { _, _ in store.refreshFilteredGridAssets(ratingFilter: minRatingFilter) }
        .onChange(of: isEditing) { _, editing in
            if editing, let sel = store.selectedAsset {
                gridWindowFits(assetID: sel.localIdentifier)
                if store.proxyCIImage == nil && !store.isLoadingAsset { store.selectAsset(sel) }
            }
            withAnimation(.easeInOut(duration: 0.18)) {
                if editing {
                    selectWorkflowPanel("adjustments")
                    if inspectorSide == "left" {
                        columnVisibility = .all
                    } else {
                        columnVisibility = .detailOnly
                        showRightInspector = true
                    }
                } else {
                    columnVisibility = .all
                    if inspectorSide == "left" { selectWorkflowPanel("projects") }
                }
            }
        }
        .onChange(of: store.selectedAlbumID) { oldID, newID in
            guard oldID != newID else { return }
            // Cancel any pending search debounce so a query typed in the outgoing album
            // cannot filter the incoming album a moment later.
            searchDebounceTask?.cancel(); searchDebounceTask = nil
            isEditing = false; searchQuery = ""; debouncedSearchTokens = []
            if newID == "RECENTLY_DELETED" {
                trashUnlocked = false; trashImages = []; trashPathToUUID = [:]
                promptUnlockTrash()
            } else {
                trashUnlocked = false
                store.loadAssets()
            }
        }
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
                if NSApp.keyWindow?.sheetParent != nil || createSheetMode != 0 || renameTargetID != nil || showPhotoRenameSheet {
                    return ev
                }
                let rawCh = ev.charactersIgnoringModifiers?.lowercased() ?? ""
                let rawFlags = ev.modifierFlags.intersection(.deviceIndependentFlagsMask)
                if NSApp.keyWindow?.firstResponder is NSTextView { return ev }
                let flags = ev.modifierFlags.intersection(.deviceIndependentFlagsMask)
                let ch = ev.charactersIgnoringModifiers?.lowercased() ?? ""
                if flags == .command && ch == "a" {
                    if store.selectedAlbumID == "RECENTLY_DELETED" && trashUnlocked {
                        selectedTrashPaths = Set(trashImages.map(\.path))
                        store.statusText = "\(selectedTrashPaths.count) selected in Trash"
                    } else {
                        store.selectAllAssets()
                    }
                    return nil
                }
                if flags == .command && (ch == "=" || ch == "+") && !isEditing { thumbSize = min(320, thumbSize + 20); return nil }
                if flags == .command && ch == "-" && !isEditing { thumbSize = max(65, thumbSize - 20); return nil }
                if flags == .command && ch == "k" { showKeywordManager.toggle(); return nil }
                if flags == .command && ch == "f" { isSearchFocused = true; return nil }
                if flags == .command && ch == "i" { withAnimation(.easeInOut(duration: 0.16)) { if inspectorSide == "right" { showRightInspector.toggle() } else { columnVisibility = (columnVisibility == .detailOnly ? .all : .detailOnly) } }; return nil }
                if flags == .command && ch == "1" { showRightInspector = true; inspectorTab = .adjustments; return nil }
                if flags == .command && ch == "2" { showRightInspector = true; inspectorTab = .metadata; return nil }
                if flags == [.command, .shift] && ch == "a" {
                    if store.selectedAlbumID == "RECENTLY_DELETED" && trashUnlocked {
                        selectedTrashPaths.removeAll()
                        store.statusText = "No selection"
                    } else {
                        store.deselectAllAssets()
                    }
                    return nil
                }
                if NSApp.keyWindow?.firstResponder is NSTextField { return ev }
                if let fr = (ev.window?.firstResponder ?? NSApp.keyWindow?.firstResponder), (fr is NSText || fr is NSTextField || String(describing: type(of: fr)).lowercased().contains("text")) { return ev }
                if flags.isEmpty && ev.keyCode == 53 {
                    if store.customCanvasPicker != .none || store.activeBrushTool > 0 || showPhotoCommanderLoupe || isLoupeZoom || showSpiritLevel || showCropOverlay {
                        store.customCanvasPicker = .none; store.activeBrushTool = 0; showPhotoCommanderLoupe = false; isLoupeZoom = false; showSpiritLevel = false; showCropOverlay = false
                        return nil
                    }
                    if isEditing { isEditing = false; activeTab = 0; return nil }
                    if store.effectiveSelectedCount > 1 || store.isAllSelected { store.clearSelection(); return nil }
                }
                if flags.isEmpty && (ev.keyCode == 36 || ev.keyCode == 76) && showCropOverlay {
                    NotificationCenter.default.post(name: NSNotification.Name("CommitCropOverlayRequest"), object: nil)
                    return nil
                }
                if flags.isEmpty && (ev.keyCode == 36 || ev.keyCode == 76 || ev.keyCode == 49) {
                    guard activeTab == 0 else { return ev }
                    if isEditing { isEditing = false; activeTab = 0 }
                    else if let sel = store.selectedAsset { if store.proxyCIImage == nil { store.selectAsset(sel) }; isEditing = true; showRightInspector = true; inspectorTab = .adjustments; activeTab = 0 }
                    return nil
                }
                if flags.isEmpty && (ev.keyCode == 51 || ev.keyCode == 117) { if store.selectedAlbumID != "RECENTLY_DELETED" { store.deleteSelectedAssets() }; return nil }
                if flags.isEmpty {
                    switch ch {
                    case "g":
                        store.activeBrushTool = 0
                        store.isPickingWhiteBalance = false
                        store.customCanvasPicker = .none
                        if isFullScreen { toggleFullScreen() }
                        activeTab = 0
                        isEditing = false
                        return nil
                    case "v": activeTab = 1; return nil
                    case "c": if store.selectedAsset != nil || isEditing { if let sel = store.selectedAsset, store.proxyCIImage == nil { store.selectAsset(sel) }; isEditing = true; activeTab = 0; store.activeBrushTool = 0; store.customCanvasPicker = .none; showCropOverlay.toggle(); return nil }
                    case "e": if store.selectedAsset != nil { isEditing.toggle(); return nil }
                    case "w": if store.selectedAsset != nil || isEditing { isEditing = true; store.activeBrushTool = 0; store.customCanvasPicker = .none; store.isPickingWhiteBalance.toggle(); return nil }
                    case "z": isLoupeZoom.toggle(); return nil
                    case "l", "`": showPhotoCommanderLoupe.toggle(); return nil
                    case "h": showHUD.toggle(); return nil
                    case "o": if store.selectedAsset != nil || isEditing { isEditing = true; showRightInspector = true; inspectorTab = .adjustments; store.activeBrushTool = (store.activeBrushTool == 2 && store.selectedBrushEffect == .dodge) ? 0 : 2; if store.activeBrushTool == 2 { store.selectedBrushEffect = .dodge }; return nil }
                    case "m": store.toggleRedMaskOverlay(); return nil
                    case "f": toggleFullScreen(); return nil
                    case "0", "1", "2", "3", "4", "5":
                        if let stars = Int(ch), (store.selectedAsset != nil || !store.selectedAssetIDs.isEmpty || store.isAllSelected) {
                            store.setRating(stars)
                            return nil
                        }
                    case "9":
                        if store.selectedAsset != nil || !store.selectedAssetIDs.isEmpty || store.isAllSelected {
                            store.toggleReject()
                            return nil
                        }
                    default: break
                    }
                }
                if flags == .shift && ch == "o" {
                    if store.selectedAsset != nil || isEditing { isEditing = true; showRightInspector = true; inspectorTab = .adjustments; store.activeBrushTool = (store.activeBrushTool == 2 && store.selectedBrushEffect == .burn) ? 0 : 2; if store.activeBrushTool == 2 { store.selectedBrushEffect = .burn }; return nil }
                }
                return ev
            }
            // selectedAlbumID already initialized on LibraryStore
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
        if clean.isEmpty {
            debouncedSearchTokens = []
            SmartSearchManager.searchResultsSnapshot = []
            store.refreshFilteredGridAssets(tokens: [], ratingFilter: minRatingFilter)
        } else {
            searchDebounceTask = Task {
                try? await Task.sleep(nanoseconds: 160_000_000)
                guard !Task.isCancelled else { return }
                let tokens = clean.split(whereSeparator: { $0.isWhitespace }).map(String.init)
                let matches = smartSearch.searchAssets(
                    tokens: tokens,
                    fallbackAssets: store.assets,
                    selectedID: store.selectedAsset?.localIdentifier,
                    isSelectedEdited: store.recipe != EditRecipe()
                )
                SmartSearchManager.searchResultsSnapshot = matches
                debouncedSearchTokens = tokens
                store.refreshFilteredGridAssets(tokens: tokens, ratingFilter: minRatingFilter)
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
            case "apertureLoupe": showPhotoCommanderLoupe.toggle()
            case "toggleHUD": showHUD.toggle()
            case "toggleFS": toggleFullScreen()
            case "prevPhoto": if store.selectedAsset?.mediaType == .video && isEditing { store.stepVideoFrame(by: -1) } else { stepPhoto(-1); gridWindowFits(assetID: store.selectedAsset?.localIdentifier ?? "") }
            case "nextPhoto": if store.selectedAsset?.mediaType == .video && isEditing { store.stepVideoFrame(by: 1) } else { stepPhoto(1); gridWindowFits(assetID: store.selectedAsset?.localIdentifier ?? "") }
            case "advanceAfterRate":
                let list = displayedGridAssets
                guard !list.isEmpty else { break }
                let activeID = store.selectedAsset?.localIdentifier ?? store.selectedAssetIDs.first
                if let activeID, let idx = list.firstIndex(where: { $0.localIdentifier == activeID }) {
                    if idx + 1 < list.count {
                        let nextAsset = list[idx + 1]
                        store.isAllSelected = false
                        store.selectedAssetIDs = [nextAsset.localIdentifier]
                        store.selectAssetFromGrid(nextAsset, isEditing: isEditing)
                        gridWindowFits(assetID: nextAsset.localIdentifier)
                    }
                } else if let fallbackIdx = store.lastRatedGridIndex {
                    let nextAsset = list[min(fallbackIdx, list.count - 1)]
                    store.isAllSelected = false
                    store.selectedAssetIDs = [nextAsset.localIdentifier]
                    store.selectAssetFromGrid(nextAsset, isEditing: isEditing)
                    gridWindowFits(assetID: nextAsset.localIdentifier)
                }
            case "saveNow": store.saveToApplePhotos()
            case "editView": if let sel = store.selectedAsset { isEditing.toggle(); if isEditing && store.proxyCIImage == nil { store.selectAsset(sel) } }
            case "renameSelected": if let a = store.selectedAsset { photoRenameText = store.customDisplayName(for: a); showPhotoRenameSheet = true }
            case "dodgeTool": if store.selectedAsset != nil || isEditing { isEditing = true; showRightInspector = true; inspectorTab = .adjustments; store.activeBrushTool = (store.activeBrushTool == 2 && store.selectedBrushEffect == .dodge) ? 0 : 2; if store.activeBrushTool == 2 { store.selectedBrushEffect = .dodge } }
            case "burnTool": if store.selectedAsset != nil || isEditing { isEditing = true; showRightInspector = true; inspectorTab = .adjustments; store.activeBrushTool = (store.activeBrushTool == 2 && store.selectedBrushEffect == .burn) ? 0 : 2; if store.activeBrushTool == 2 { store.selectedBrushEffect = .burn } }
            case "showShortcuts": showShortcutsSheet.toggle()
            case "showLicenses": showLicensesSheet.toggle()
            case "keywordManager": showKeywordManager.toggle()
            case "dupVersion": store.duplicateCurrentVersion()
            case "newVersionMaster": store.createNewVersionFromMaster()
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
                PhotoCommanderHUDView(store: store, isPresented: $showHUD)
                    .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topTrailing)
                    .padding(20)
            }
            if showWelcome { WelcomeHUDView(store: store, isPresented: $showWelcome, onOpenLatestRAW: { if store.selectedAsset != nil { isEditing = true; showRightInspector = true; inspectorTab = .adjustments } }, onOpenMap: { activeTab = 1 }) }
            if let prog = store.exportProgress {
                ZStack {
                    Color.black.opacity(0.45).ignoresSafeArea()
                    VStack(spacing: 10) {
                        HStack(spacing: 10) {
                            ProgressView().controlSize(.small)
                            Text(store.statusText).font(.headline.monospacedDigit()).foregroundColor(.white).lineLimit(1)
                            Spacer()
                            Text("\(Int((min(1.0, max(0.0, prog)) * 100).rounded()))%").font(.headline.monospacedDigit()).foregroundColor(.orange)
                        }
                        ProgressView(value: min(1.0, max(0.0, prog)), total: 1.0).progressViewStyle(.linear).tint(.orange)
                        HStack {
                            Spacer()
                            Button("Cancel") { store.isExternalTaskCancelled = true; store.exportProgress = nil }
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


    @ViewBuilder private func createItemSheetView(mode: Int) -> some View {
            VStack(alignment: .leading, spacing: 14) {
                Text(mode == 1 ? "New Folder" : (mode == 2 ? "New Album" : "New Smart Album")).font(.headline)
                TextField("Name...", text: $newItemTitle)
                    .textFieldStyle(.roundedBorder)
                    .onSubmit {
                        guard !newItemTitle.trimmingCharacters(in: .whitespaces).isEmpty else { return }
                        if let pid = targetParentFolderID { expandedFolderIDs.insert(pid) }
                        if mode == 1 { store.createApplePhotosFolder(title: newItemTitle, parentFolderID: targetParentFolderID) }
                        else if mode == 2 { store.createApplePhotosAlbum(title: newItemTitle, parentFolderID: targetParentFolderID, addSelected: true) }
                        else if mode == 3 { store.createCustomSmartAlbum(title: newItemTitle, criterion: newSmartCriterion, parentFolderID: targetParentFolderID) }
                        createSheetMode = 0
                    }
                if mode == 3 {
                    Picker("Rule", selection: $newSmartCriterion) { ForEach(SmartCriterion.allCases, id: \.self) { c in Text(c.rawValue).tag(c) } }
                }
                HStack {
                    Button("Cancel") { createSheetMode = 0 }; Spacer()
                    Button("Create") {
                        if let pid = targetParentFolderID { expandedFolderIDs.insert(pid) }
                        if mode == 1 { store.createApplePhotosFolder(title: newItemTitle, parentFolderID: targetParentFolderID) }
                        else if mode == 2 { store.createApplePhotosAlbum(title: newItemTitle, parentFolderID: targetParentFolderID, addSelected: true) }
                        else if mode == 3 { store.createCustomSmartAlbum(title: newItemTitle, criterion: newSmartCriterion, parentFolderID: targetParentFolderID) }
                        createSheetMode = 0
                    }.buttonStyle(.borderedProminent).tint(.orange).disabled(newItemTitle.trimmingCharacters(in: .whitespaces).isEmpty)
                }
            }.padding(20).frame(width: 340)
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

    var leftPhotoCommanderInspector: some View {
        VStack(spacing: 0) {
            HStack(spacing: 6) {
                HStack(spacing: 2) {
                    ForEach(Array(visibleWorkflowPanels.enumerated()), id: \.element) { idx, panelID in
                        let def = PCWorkflowPanel.def(panelID)
                        let active = (leftInspectorTab == idx)
                        Button(action: { withAnimation(.easeOut(duration: 0.14)) { leftInspectorTab = idx } }) {
                            HStack(spacing: 4) {
                                Image(systemName: def.icon)
                                    .font(.system(size: 10, weight: .semibold))
                                    .foregroundColor(active ? .orange : Color.white.opacity(0.55))
                                Text(def.label)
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
                    Toggle("Show Tether tab in sidebar", isOn: $showTetherTab)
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
                Button(action: { showWorkspaceCustomizer = true }) {
                    Image(systemName: "rectangle.grid.1x2")
                        .font(.system(size: 10.5, weight: .medium))
                        .foregroundColor(Color.white.opacity(0.75))
                        .frame(width: 24, height: 24)
                        .background(Color.white.opacity(0.06), in: RoundedRectangle(cornerRadius: 6, style: .continuous))
                }
                .buttonStyle(.plain)
                .help("Customize Workspace Panels (Capture One style)")
            }
            .padding(.horizontal, 10)
            .padding(.top, 8)
            .padding(.bottom, 6)
            Divider().opacity(0.15)
            switch visibleWorkflowPanels[safe: leftInspectorTab] ?? "projects" {
            case "info":
                MetadataInspectorView(store: store) { isEditing = false; activeTab = 1 }
            case "adjustments":
                AdjustmentsInspectorView(store: store)
            case "tether":
                TetheredCaptureInspectorView(store: store)
            default:
                sidebarView
            }
        }
        .frame(minWidth: 0, maxWidth: .infinity, maxHeight: .infinity)
        .clipped()
        .onChange(of: visibleWorkflowPanels) { _, _ in clampWorkflowTab() }
        .sheet(isPresented: $showWorkspaceCustomizer) {
            WorkspaceCustomizerSheet(
                panelOrderRaw: $workflowPanelOrderRaw,
                hiddenPanelsRaw: $hiddenWorkflowPanelsRaw,
                showTetherTab: $showTetherTab,
                inspectorSide: $inspectorSide,
                leftInspectorWidth: $leftInspectorWidth,
                rightInspectorWidth: $rightInspectorWidth
            )
        }
    }

    var sidebarView: some View {
        VStack(spacing: 0) {
            libraryTreeContent
        }
        .background(Color(red: 0.14, green: 0.15, blue: 0.17))
        .onChange(of: expandedFolderIDs) { UserDefaults.standard.set(Array(expandedFolderIDs), forKey: "lastExpandedFolderIDs") }
    }

    var libraryTreeContent: some View {
            ScrollView {
                VStack(alignment: .leading, spacing: 2) {
                    Text("Bibliotek").font(.caption2.bold()).foregroundColor(.secondary).padding(.horizontal, 10).padding(.top, 8)
                    sidebarRow(id: "COLLECTIONS_HOME", title: "Samlinger", icon: "rectangle.stack", isFolder: false, depth: 0)
                    sidebarRow(id: "ALL_PHOTOS", title: "Bibliotek", icon: "photo.on.rectangle.angled", isFolder: false, depth: 0)
                    sidebarRow(id: "PEOPLE_ALL", title: "People & Pets", icon: "person.2", isFolder: false, depth: 0)
                    sidebarRow(id: "MEMORIES_ALL", title: "Minder", icon: "sparkles", isFolder: false, depth: 0)
                    sidebarRow(id: "OTHER_MAP", title: "Kort", icon: "map", isFolder: false, depth: 0)
                    sidebarRow(id: "RECENTLY_DELETED", title: "Papirkurv", icon: "trash", isFolder: false, depth: 0)
                    ForEach(store.smartAlbums) { n in
                        sidebarRow(id: n.id, title: n.title, icon: n.icon, isFolder: false, depth: 0)
                    }

                    Divider().padding(.vertical, 6)
                    Button(action: { withAnimation(.easeInOut(duration: 0.15)) { expandMediaTypes.toggle() } }) {
                        HStack(spacing: 4) {
                            Image(systemName: expandMediaTypes ? "chevron.down" : "chevron.right").font(.system(size: 9, weight: .bold)).foregroundColor(.secondary)
                            Text("Mediatyper").font(.caption2.bold()).foregroundColor(.secondary)
                            Spacer()
                        }.padding(.horizontal, 10).contentShape(Rectangle())
                    }.buttonStyle(.plain)
                    if expandMediaTypes {
                        let mediaItems: [(String, String, String)] = [
                            ("MEDIA_VIDEO", "Videoer", "video"),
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
                            Text("Andet").font(.caption2.bold()).foregroundColor(.secondary)
                            Spacer()
                        }.padding(.horizontal, 10).contentShape(Rectangle())
                    }.buttonStyle(.plain)
                    if expandOthers {
                        let otherItems: [(String, String, String, Bool)] = [
                            ("OTHER_FAV", "Favoritter", "heart", false),
                            ("RECENTLY_DELETED", "Recently Deleted", "trash", true),
                            ("OTHER_DUPLICATES", "Dubleter", "square.on.square", false),
                            ("OTHER_TAKEN_BY_ME", "Taget af mig", "person.crop.rectangle", false),
                            ("OTHER_IDS", "Id-dokumenter", "person.text.rectangle", false),
                            ("OTHER_RECEIPTS", "Kvitteringer", "receipt", false),
                            ("OTHER_HANDWRITING", "Handwriting", "pencil.tip", false),
                            ("OTHER_ILLUSTRATIONS", "Illustrationer", "scribble.variable", false),
                            ("OTHER_RECENT_SAVED", "Gemt for nylig", "square.and.arrow.down", false),
                            ("OTHER_EDITED", "Redigeret for nylig", "slider.horizontal.3", false),
                            ("OTHER_SHARED", "Delt for nylig", "square.and.arrow.up", false),
                            ("OTHER_DOCS", "Dokumenter", "doc.text", false),
                            ("OTHER_IMPORTED", "Importeret", "square.and.arrow.down.on.square", false),
                            ("OTHER_MAP", "Kort", "map", false)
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
                            Button("New Folder") { DispatchQueue.main.async { targetParentFolderID = store.isFolderID(store.selectedAlbumID) ? store.selectedAlbumID : nil; newItemTitle = ""; createSheetMode = 1 } }
                            Button("New Album") { DispatchQueue.main.async { targetParentFolderID = store.isFolderID(store.selectedAlbumID) ? store.selectedAlbumID : nil; newItemTitle = ""; createSheetMode = 2 } }
                            Button("New Slideshow...") {
                                let sid = store.selectedAlbumID
                                let isContainer = !sid.isEmpty && !sid.hasPrefix("MEDIA_") && !sid.hasPrefix("OTHER_") && !["ALL_PHOTOS", "RECENTLY_DELETED", "COLLECTIONS_HOME", "PEOPLE_ALL", "MEMORIES_ALL", "ALL_ALBUMS"].contains(sid)
                                let albumTitle = store.flatAlbumTree.first(where: { $0.id == sid })?.title ?? "Album"
                                slideshowTargetFolderID = isContainer ? sid : nil
                                newSlideshowDraft = "\(albumTitle) Slideshow"
                                showNewSlideshowPrompt = true
                            }
                            Button("New Smart Album") {
                                DispatchQueue.main.async {
                                    editingSmartAlbumID = nil
                                    if store.isFolderID(store.selectedAlbumID) {
                                        targetParentFolderID = store.selectedAlbumID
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
                                        targetParentFolderID = findParent(of: store.selectedAlbumID, in: store.albumTree)
                                    }
                                    newItemTitle = ""
                                    createSheetMode = 3
                                }
                            }
                            if !store.isFolderID(store.selectedAlbumID) && !store.selectedAlbumID.hasPrefix("SMART_") && store.selectedAlbumID != "ALL_PHOTOS" && store.selectedAlbumID != "RECENTLY_DELETED" && store.selectedAlbumID != "COLLECTIONS_HOME" {
                                Button("New Sub-Smart Album in Selected Album") {
                                    let aid = store.selectedAlbumID
                                    DispatchQueue.main.async {
                                        expandedFolderIDs.insert(aid)
                                        targetParentFolderID = aid
                                        editingSmartAlbumID = nil
                                        newItemTitle = ""
                                        createSheetMode = 3
                                    }
                                }
                            }
                        } label: {
                            Image(systemName: "plus.circle.fill").foregroundColor(.orange)
                        }.buttonStyle(.plain)
                    }.padding(.horizontal, 10)

                    ForEach(slideshowStore.projects.filter { ($0.parentFolderID ?? "").isEmpty }) { proj in
                        savedSlideshowRow(proj, depth: 0)
                    }

                    ForEach(visibleTreeRows, id: \.self) { n in
                        let nestedSlideshows = slideshowStore.projects.filter { $0.parentFolderID == n.id }
                        let hasKids = !(n.children?.isEmpty ?? true) || !nestedSlideshows.isEmpty
                        sidebarRow(id: n.id, title: n.title, icon: n.icon, isFolder: n.isFolder, depth: n.depth, hasChildren: hasKids)
                        if expandedFolderIDs.contains(n.id) {
                            ForEach(nestedSlideshows) { proj in
                                savedSlideshowRow(proj, depth: n.depth + 1)
                            }
                        }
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
    private var gridSource: [PHAsset] {
        // Never expose a list loaded for a different album to the grid or the filmstrip.
        guard store.loadedGridAlbumID == store.selectedAlbumID else { return [] }
        let hasActiveFilter = !store.gridFilterTokens.isEmpty
            || store.gridFilterRating > 0
            || store.exactRatingFilter >= 0
        if hasActiveFilter { return store.filteredGridAssets }
        return store.filteredGridAssets.isEmpty ? store.assets : store.filteredGridAssets
    }

    private var displayedGridAssets: [PHAsset] {
        guard gridSource.count > gridWindowSize else { return gridSource }
        return Array(gridSource.prefix(gridWindowSize))
    }

    private func gridWindowFits(assetID: String) {
        let src = gridSource
        guard src.count > gridWindowSize else { return }
        if let idx = src.firstIndex(where: { $0.localIdentifier == assetID }), idx >= gridWindowSize - 40 {
            gridWindowSize = min(src.count, max(gridWindowSize + 400, idx + 200))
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
        verifyMacPasswordAndUnlock()
    }

    func verifyMacPasswordAndUnlock() {
        let context = LAContext()
        var authError: NSError?
        guard context.canEvaluatePolicy(.deviceOwnerAuthentication, error: &authError) else {
            self.trashPasswordError = true
            self.showTrashAuthSheet = true
            return
        }
        context.evaluatePolicy(
            .deviceOwnerAuthentication,
            localizedReason: "Unlock Recently Deleted originals"
        ) { success, _ in
            DispatchQueue.main.async {
                if success {
                    self.showTrashAuthSheet = false
                    self.trashPasswordInput = ""
                    self.trashPasswordError = false
                    self.trashUnlocked = true
                    self.loadTrashedOriginalsFromSystemLibrary()
                } else {
                    self.trashPasswordError = true
                }
            }
        }
    }

    func loadTrashedOriginalsFromSystemLibrary() {
        DispatchQueue.global(qos: .userInitiated).async {
            var foundURLs: [URL] = []
            var pathToUUID: [String: String] = [:]
            let fm = FileManager.default
            if let dbURL = ApplePhotosKeywordReader.photosDatabaseURL(),
               let libURL = ApplePhotosKeywordReader.systemLibraryURL() {
                let originalsBase = libURL.appendingPathComponent("originals")
                let derivBase = libURL.appendingPathComponent("resources/derivatives")
                let mastersDeriv = derivBase.appendingPathComponent("masters")
                let rendersBase = libURL.appendingPathComponent("resources/renders")
                let cplBase = libURL.appendingPathComponent("resources/cpl")

                let uri = "file:" + (dbURL.path.addingPercentEncoding(withAllowedCharacters: .urlPathAllowed) ?? dbURL.path) + "?mode=ro"
                var db: OpaquePointer?
                if sqlite3_open_v2(uri, &db, SQLITE_OPEN_READONLY | SQLITE_OPEN_URI, nil) == SQLITE_OK {
                    defer { sqlite3_close(db) }
                    let sql = "SELECT UPPER(COALESCE(ZUUID, '')), COALESCE(ZDIRECTORY, ''), COALESCE(ZFILENAME, '') FROM ZASSET WHERE COALESCE(ZTRASHEDSTATE, 0) > 0 ORDER BY ZTRASHEDDATE DESC;"
                    var bucketCache: [String: [String: URL]] = [:]
                    let searchBases = [derivBase, mastersDeriv, rendersBase, cplBase]
                    var stmt: OpaquePointer?
                    if sqlite3_prepare_v2(db, sql, -1, &stmt, nil) == SQLITE_OK {
                        while sqlite3_step(stmt) == SQLITE_ROW {
                            let uuid = sqlite3_column_text(stmt, 0).map { String(cString: $0) } ?? ""
                            let dir = sqlite3_column_text(stmt, 1).map { String(cString: $0) } ?? ""
                            let file = sqlite3_column_text(stmt, 2).map { String(cString: $0) } ?? ""

                            let origPath = originalsBase.appendingPathComponent(dir).appendingPathComponent(file)
                            if !dir.isEmpty && !file.isEmpty && fm.fileExists(atPath: origPath.path) {
                                foundURLs.append(origPath)
                                pathToUUID[origPath.path] = uuid
                                continue
                            }
                            if !uuid.isEmpty {
                                let bucket = String(uuid.prefix(1))
                                var matchedURL: URL? = nil
                                for base in searchBases {
                                    let cacheKey = base.path + "/" + bucket
                                    let index: [String: URL]
                                    if let existing = bucketCache[cacheKey] {
                                        index = existing
                                    } else {
                                        var built: [String: URL] = [:]
                                        let folder = base.appendingPathComponent(bucket)
                                        if let items = try? fm.contentsOfDirectory(at: folder, includingPropertiesForKeys: nil) {
                                            for item in items {
                                                let name = item.lastPathComponent.uppercased()
                                                let key = name.count >= 36 ? String(name.prefix(36)) : name
                                                if built[key] == nil { built[key] = item }
                                            }
                                        }
                                        bucketCache[cacheKey] = built
                                        index = built
                                    }
                                    if let hit = index[uuid] {
                                        matchedURL = hit
                                        break
                                    }
                                }
                                if let matchedURL {
                                    foundURLs.append(matchedURL)
                                    pathToUUID[matchedURL.path] = uuid
                                } else {
                                    let p = URL(fileURLWithPath: "/icloud-trashed/\(file.isEmpty ? uuid : file)")
                                    foundURLs.append(p)
                                    pathToUUID[p.path] = uuid
                                }
                            }
                        }
                        sqlite3_finalize(stmt)
                    }
                }
            }
            DispatchQueue.main.async {
                self.trashImages = foundURLs
                self.trashPathToUUID = pathToUUID
                self.store.statusText = "Recently Deleted: \(foundURLs.count) photo(s)"
            }
        }
    }

    private func pcTrashLog(_ msg: String) {
        let text = String(format: "[%.0f] %@\n", Date().timeIntervalSince1970, msg)
        if let d = text.data(using: .utf8) {
            let url = URL(fileURLWithPath: "/tmp/pc_delete_debug.log")
            if let fh = FileHandle(forWritingAtPath: url.path) {
                fh.seekToEndOfFile(); try? fh.write(contentsOf: d); try? fh.close()
            } else {
                try? d.write(to: url)
            }
        }
    }

    func permanentlyDeleteTrashPaths(_ paths: Set<String>) {
        guard !paths.isEmpty else { return }
        // Resolve the exact Apple Photos asset UUID we recorded when reading the trashed rows.
        // Guessing UUIDs from file names fails for most iCloud-trashed assets, so nothing got purged.
        let uuids = Set(paths.compactMap { trashPathToUUID[$0] }.filter { !$0.isEmpty })
        pcTrashLog("TRASH purge paths=\(paths.count) mappedUUIDs=\(uuids.count) trashImages=\(trashImages.count)")
        guard !uuids.isEmpty else {
            let msg = "Could not match selected trash items to Apple Photos assets (\(paths.count) selected)."
            store.statusText = msg
            pcTrashLog("TRASH NO_UUIDS: \(msg)")
            let alert = NSAlert(); alert.messageText = "Delete Failed"; alert.informativeText = msg
            alert.alertStyle = .warning; alert.addButton(withTitle: "OK"); alert.runModal()
            return
        }
        let auth = PHPhotoLibrary.authorizationStatus(for: .readWrite)
        let trashCol = PHAssetCollectionSubtype(rawValue: 1000000201).flatMap { PHAssetCollection.fetchAssetCollections(with: .smartAlbum, subtype: $0, options: nil).firstObject }
        let allTrash = trashCol.map { PHAsset.fetchAssets(in: $0, options: nil) }
        pcTrashLog("TRASH auth=\(auth.rawValue) trashCol=\(trashCol?.localIdentifier ?? "nil") photoKitTrashCount=\(allTrash?.count ?? -1)")
        var matched: [PHAsset] = []
        // PhotoKit on macOS can report an empty Recently Deleted smart album even when the
        // library DB still lists trashed assets. Resolve by local identifier as well.
        let candidateIDs = uuids.map { $0 + "/L0/001" }
        PHAsset.fetchAssets(withLocalIdentifiers: candidateIDs, options: nil).enumerateObjects { a, _, _ in
            if uuids.contains(String(a.localIdentifier.prefix(36)).uppercased()) { matched.append(a) }
        }
        if matched.isEmpty, let allTrash {
            allTrash.enumerateObjects { a, _, _ in
                if uuids.contains(String(a.localIdentifier.prefix(36)).uppercased()) { matched.append(a) }
            }
        }
        pcTrashLog("TRASH matchedByID=\(matched.count) requested=\(uuids.count)")
        guard !matched.isEmpty else {
            let msg = "macOS restricts third-party apps from purging Apple Photos Recently Deleted / iCloud trash (PhotoKit shows \(allTrash?.count ?? -1) items). Opening Apple Photos — use Recently Deleted → Delete Permanently."
            store.statusText = msg
            pcTrashLog("TRASH NO_MATCH: \(msg)")
            if let url = URL(string: "photos://") { NSWorkspace.shared.open(url) }
            return
        }
        let purgedUUIDs = Set(matched.map { String($0.localIdentifier.prefix(36)).uppercased() })
        PHPhotoLibrary.shared().performChanges({
            PHAssetChangeRequest.deleteAssets(matched as NSFastEnumeration)
        }) { ok, err in
            Task { @MainActor in
                self.pcTrashLog("TRASH result ok=\(ok) err=\(String(describing: err))")
                if ok {
                    let dropped = paths.filter { purgedUUIDs.contains(self.trashPathToUUID[$0] ?? "") }
                    self.trashImages.removeAll { dropped.contains($0.path) }
                    self.selectedTrashPaths.subtract(dropped)
                    self.trashPathToUUID = self.trashPathToUUID.filter { !dropped.contains($0.key) }
                    self.store.invalidateAlbumCache()
                    self.store.statusText = "Permanently deleted \(matched.count) photo(s) from Apple Photos and iCloud"
                } else {
                    let msg = "Could not delete from Apple Photos: \(err?.localizedDescription ?? "Unknown")"
                    self.store.statusText = msg
                    let alert = NSAlert(); alert.messageText = "Delete Failed"; alert.informativeText = msg
                    alert.alertStyle = .warning; alert.addButton(withTitle: "OK"); alert.runModal()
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
            store.statusText = delta > 0 ? "Rotated 90° left" : "Rotated 90° right"
        }
    }

    private static var _cachedEditors: [(String, URL)]? = nil
    private static var _cachedEditorsAt: CFTimeInterval = 0
    private static var cachedEditors: [(String, URL)] {
        let now = CACurrentMediaTime()
        if let list = _cachedEditors, (now - _cachedEditorsAt) < 30 { return list }
        guard let shared = LibraryStore.shared else { return _cachedEditors ?? [] }
        let list = shared.installedExternalEditors()
        _cachedEditors = list; _cachedEditorsAt = now
        return list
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
                        store.selectAsset(asset)
                        if LibraryStore.isRAWAsset(asset) {
                            isEditing = true; showRightInspector = true; inspectorTab = .adjustments
                        } else {
                            isEditing = true; showRightInspector = true; inspectorTab = .adjustments
                        }
                    },
                    onSingleTap: {
                        guard !isEditing else { return }
                        let flags = NSApp.currentEvent?.modifierFlags ?? []
                        let id = asset.localIdentifier
                        if flags.contains(.command) {
                            var nextIDs = store.isAllSelected ? Set(displayedGridAssets.map(\.localIdentifier)) : store.selectedAssetIDs
                            if store.isAllSelected { store.isAllSelected = false }
                            if nextIDs.contains(id) {
                                nextIDs.remove(id)
                                store.selectedAssetIDs = nextIDs
                                if store.selectedAsset?.localIdentifier == id {
                                    store.selectedAsset = displayedGridAssets.first(where: { nextIDs.contains($0.localIdentifier) })
                                }
                            } else {
                                nextIDs.insert(id)
                                store.selectedAssetIDs = nextIDs
                                store.selectAssetFromGrid(asset, isEditing: isEditing)
                            }
                        } else if flags.contains(.shift), let anchorID = store.selectedAsset?.localIdentifier {
                            let list = displayedGridAssets
                            if let idxA = list.firstIndex(where: { $0.localIdentifier == anchorID }),
                               let idxB = list.firstIndex(where: { $0.localIdentifier == id }) {
                                if store.isAllSelected { store.isAllSelected = false }
                                let lo = min(idxA, idxB), hi = max(idxA, idxB)
                                store.selectedAssetIDs.formUnion(list[lo...hi].map(\.localIdentifier))
                            }
                        } else if !store.isAllSelected && store.selectedAssetIDs.count > 1 && store.selectedAssetIDs.contains(id) {
                            if store.selectedAsset?.localIdentifier != id {
                                store.selectAssetFromGrid(asset, isEditing: isEditing)
                            }
                        } else {
                            if store.isAllSelected { store.isAllSelected = false }
                            if store.selectedAssetIDs != [id] {
                                store.selectedAssetIDs = [id]
                            }
                            gridWindowFits(assetID: id)
                            if store.selectedAsset?.localIdentifier != id {
                                store.selectAssetFromGrid(asset, isEditing: isEditing)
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
                        Button("Edit RAW in RAW Engine") {
                            store.selectAsset(asset)
                            isEditing = true; showRightInspector = true; inspectorTab = .adjustments
                        }
                        Divider()
                        ForEach(Self.cachedEditors, id: \.1) { appName, appURL in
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
                            store.isAllSelected = false
                            store.selectedAssetIDs = [asset.localIdentifier]
                        }
                        store.showExportDialog()
                    }) { Label(store.effectiveSelectedCount > 1 ? "Export \(store.effectiveSelectedCount) Photos (JPG / TIFF / PNG)..." : "Export as JPG / TIFF / PNG...", systemImage: "photo.badge.arrow.down") }
                    Button(action: {
                        if !(store.isAllSelected || store.selectedAssetIDs.contains(asset.localIdentifier)) {
                            store.isAllSelected = false
                            store.selectedAssetIDs = [asset.localIdentifier]
                        }
                        store.shareSelectedAssets()
                    }) {
                        Label(store.effectiveSelectedCount > 1 ? "Share \(store.effectiveSelectedCount) Photos..." : "Share...", systemImage: "square.and.arrow.up")
                    }
                    Button(action: {
                        if !(store.isAllSelected || store.selectedAssetIDs.contains(asset.localIdentifier)) {
                            store.isAllSelected = false
                            store.selectedAssetIDs = [asset.localIdentifier]
                        }
                        photoRenameText = store.customDisplayName(for: asset)
                        showPhotoRenameSheet = true
                    }) {
                        Label(store.effectiveSelectedCount > 1 ? "Rename \(store.effectiveSelectedCount) Photos..." : "Rename Photo...", systemImage: "pencil")
                    }
                    if store.effectiveSelectedCount >= 2 && (store.isAllSelected || store.selectedAssetIDs.contains(asset.localIdentifier)) {
                        Button(action: { store.openPanoramaPreview() }) { Label("Stitch Panorama (\(store.effectiveSelectedCount) Photos)...", systemImage: "pano") }
                        if store.isPanoramaAsset(asset) || store.effectiveSelectedCount > 1 {
                            Button(action: {
                                if !(store.isAllSelected || store.selectedAssetIDs.contains(asset.localIdentifier)) {
                                    store.selectedAssetIDs = [asset.localIdentifier]
                                    store.selectAsset(asset)
                                }
                                store.copyPanoramasToAIDesktop(onlyPanoramas: true)
                            }) {
                                Label("Kopier panorama til AI på Desktop", systemImage: "pano.fill")
                            }
                        }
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
                        Button("Purge in Apple Photos...", role: .destructive) {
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
                                        displayName: store.customDisplayName(for: asset),
                                        stackCount: nil,
                                        onToggleStack: {},
                                        onDoubleTap: { store.selectAsset(asset); isEditing = true; showRightInspector = true },
                                        onSingleTap: { store.selectAssetFromGrid(asset, isEditing: false) }
                                    ).equatable()
                                }
                            }.padding(10)
                        }
                    }
                } else if store.selectedAlbumID == "RECENTLY_DELETED" && trashUnlocked {
                    VStack(spacing: 0) {
                        HStack(spacing: 10) {
                            Image(systemName: "trash.fill").foregroundColor(.orange)
                            Text("Recently Deleted (\(trashImages.count) items)").font(.caption.bold())
                            if !trashImages.isEmpty {
                                Button(selectedTrashPaths.count == trashImages.count ? "Deselect All" : "Select All (⌘A)") {
                                    if selectedTrashPaths.count == trashImages.count {
                                        selectedTrashPaths.removeAll()
                                    } else {
                                        selectedTrashPaths = Set(trashImages.map(\.path))
                                    }
                                }
                                .controlSize(.small)
                            }
                            Spacer()
                            if !selectedTrashPaths.isEmpty {
                                Button("Purge in Apple Photos...", role: .destructive) {
                                    permanentlyDeleteTrashPaths(selectedTrashPaths)
                                }
                                .buttonStyle(.borderedProminent).tint(.red).controlSize(.small)
                            }
                            Button("Empty Recently Deleted in Apple Photos...") {
                                store.statusText = "In Apple Photos: Recently Deleted → Select All → Delete Permanently"
                                if let url = URL(string: "photos://") { NSWorkspace.shared.open(url) }
                            }
                            .controlSize(.small)                        }
                        .padding(.horizontal, 14).padding(.vertical, 8)
                        .background(Color.white.opacity(0.05))
                        Text("macOS does not allow third-party apps to permanently purge Apple Photos Recently Deleted / iCloud trash. Use Apple Photos → Recently Deleted → Delete Permanently to free iCloud space.")
                            .font(.system(size: 10.5)).foregroundColor(.secondary)
                            .padding(.horizontal, 14).padding(.vertical, 6)
                            .frame(maxWidth: .infinity, alignment: .leading)
                            .background(Color.white.opacity(0.04))

                        ScrollView {
                            LazyVGrid(columns: [GridItem(.adaptive(minimum: CGFloat(thumbSize), maximum: CGFloat(thumbSize) + 60), spacing: 12)], spacing: 12) {
                                ForEach(trashImages.map(\.path), id: \.self) { path in
                                    let url = URL(fileURLWithPath: path)
                                    let isSel = selectedTrashPaths.contains(path)
                                    VStack(spacing: 4) {
                                        AsyncTrashThumbView(url: url, size: CGFloat(thumbSize))
                                            .overlay(
                                                RoundedRectangle(cornerRadius: 6)
                                                    .stroke(isSel ? Color.red : Color.clear, lineWidth: 2.5)
                                            )
                                        Text(url.lastPathComponent).font(.system(size: 10)).lineLimit(1).foregroundColor(isSel ? .white : .secondary)
                                    }
                                    .contentShape(Rectangle())
                                    .onTapGesture {
                                        let flags = NSEvent.modifierFlags
                                        if flags.contains(.command) {
                                            if isSel { selectedTrashPaths.remove(path) } else { selectedTrashPaths.insert(path) }
                                            lastSelectedTrashPath = path
                                        } else if flags.contains(.shift),
                                                  let anchor = lastSelectedTrashPath,
                                                  let idxA = trashImages.firstIndex(where: { $0.path == anchor }),
                                                  let idxB = trashImages.firstIndex(where: { $0.path == path }) {
                                            let slice = trashImages[min(idxA, idxB)...max(idxA, idxB)].map(\.path)
                                            selectedTrashPaths.formUnion(slice)
                                        } else {
                                            selectedTrashPaths = [path]
                                            lastSelectedTrashPath = path
                                        }
                                    }
                                    .contextMenu {
                                        Button("Open Apple Photos to Recover...") {
                                            if let pURL = URL(string: "photos://") { NSWorkspace.shared.open(pURL) }
                                        }
                                        Divider()
                                        Button("Purge in Apple Photos...", role: .destructive) {
                                            let targets = selectedTrashPaths.contains(path) ? selectedTrashPaths : [path]
                                            permanentlyDeleteTrashPaths(targets)
                                        }
                                    }
                                }
                            }.padding(16)
                        }
                    }
                } else if store.selectedAlbumID == "RECENTLY_DELETED" {
                    VStack(spacing: 14) {
                        Spacer()
                        Image(systemName: "lock.shield.fill").font(.system(size: 42)).foregroundColor(.orange)
                        Text("Recently Deleted is locked").font(.headline)
                        Text("Enter the password for \(NSFullUserName()) to view \(smartSearch.otherCounts["RECENTLY_DELETED"] ?? 0) deleted photos.").font(.caption).foregroundColor(.secondary).multilineTextAlignment(.center).frame(maxWidth: 340)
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
                VStack(spacing: 0) {
                if store.selectedAlbumID.hasPrefix("SLIDESHOW_"),
                   let activeProj = slideshowStore.projects.first(where: { $0.id == store.selectedAlbumID }) {
                    HStack(spacing: 10) {
                        Image(systemName: "play.rectangle.fill").foregroundColor(.orange)
                        Text(activeProj.title).font(.headline)
                        Text("(\(gridSource.count) slides)").font(.caption).foregroundColor(.secondary)
                        Spacer()
                        if store.effectiveSelectedCount > 0 {
                            Button("Remove Selected") {
                                slideshowStore.removeAssets(withIDs: store.resolvedKeywordTargetIDs(), fromSlideshowID: activeProj.id)
                                store.clearSelection()
                                store.loadAssets()
                            }.controlSize(.small)
                        }
                        Button { launchSavedSlideshow(activeProj) } label: { Label("Play Slideshow", systemImage: "play.fill") }
                            .buttonStyle(.borderedProminent).tint(.orange).controlSize(.small)
                            .disabled(gridSource.isEmpty)
                    }
                    .padding(.horizontal, 14).padding(.vertical, 8)
                    .background(Color.white.opacity(0.05))
                }
                NativePhotoGridView(
                    assets: gridSource,
                    listRevision: store.gridListRevision,
                    store: store,
                    thumbSize: thumbSize,
                    isEditing: isEditing,
                    onOpenEdit: { asset in
                        store.selectAsset(asset)
                        isEditing = true
                        showRightInspector = true
                        inspectorTab = .adjustments
                    }
                )

                .dropDestination(for: URL.self) { urls, _ in
                    store.importURLs(urls, targetCollectionID: store.selectedAlbumID)
                    return true
                }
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
                PhotoCommanderVideoPlayerView(player: player)
                    .padding(isFullScreen ? 0 : 12)
            }
            let activeImg = store.selectedAsset?.mediaType == .video ? nil : (showBefore ? (store.originalImage ?? store.previewImage) : (store.previewImage ?? store.originalImage))
            if store.selectedAsset != nil && store.selectedAsset?.mediaType != .video {
                let img = activeImg ?? NSImage()
                if true {
                    Group {
                        if splitCompare, let orig = store.originalImage, let edited = store.previewImage {
                            SplitCompareCurtain(beforeImage: orig, afterImage: edited, position: $splitPosition, isLoupe: false)
                        } else {
                            MetalLivePreviewView(store: store, fallbackImage: img, showBefore: showBefore, isZoomed1to1: isLoupeZoom, assetID: store.selectedAsset?.localIdentifier ?? "", onZoomChanged: { isLoupeZoom = $0 }).equatable()
                        }
                    }
                        .overlay {
                            if store.activeBrushTool > 0 {
                                BrushCursorOverlay(store: store, isDraggingBrush: $isDraggingBrush)
                            }
                            if store.showMaskOverlay {
                                RedMaskOverlayView(store: store)
                            }
                            if (store.showSpotPins || store.activeBrushTool == 1) && !store.recipe.spots.isEmpty {
                                GeometryReader { geo in
                                    let gw = max(1, geo.size.width), gh = max(1, geo.size.height)
                                    let iSz = store.proxyCIImage?.extent.size ?? store.previewImage?.size ?? store.originalImage?.size ?? CGSize(width: gw, height: gh)
                                    let zScale = store.metalRenderer?.zoomScale ?? 1.0
                                    let zPan = store.metalRenderer?.panOffset ?? .zero
                                    let sc = min(gw / max(1, iSz.width), gh / max(1, iSz.height)) * zScale
                                    let w = max(1, iSz.width * sc), h = max(1, iSz.height * sc)
                                    let ox = (gw - w) * 0.5 + zPan.width, oy = (gh - h) * 0.5 + zPan.height
                                    ZStack {
                                        ForEach(store.recipe.spots) { spot in
                                            let px = ox + CGFloat(spot.targetX) * w
                                            let py = oy + CGFloat(spot.targetY) * h
                                            let d = max(20.0, min(44.0, CGFloat(spot.radius) * w * 2.4))
                                            Button {
                                                store.removeSpot(id: spot.id)
                                            } label: {
                                                ZStack {
                                                    Circle()
                                                        .stroke(Color.orange, lineWidth: 1.5)
                                                        .background(Circle().fill(Color.orange.opacity(0.16)))
                                                        .frame(width: d, height: d)
                                                    Image(systemName: "xmark")
                                                        .font(.system(size: 8, weight: .bold))
                                                        .foregroundColor(.white)
                                                        .shadow(color: .black.opacity(0.75), radius: 1.5)
                                                }
                                            }
                                            .buttonStyle(.plain)
                                            .help("Click to remove this spot heal")
                                            .position(x: px, y: py)
                                            .zIndex(20)
                                        }
                                    }
                                }
                            }
                            let anyPick = store.customCanvasPicker != .none || store.isPickingWhiteBalance || store.isPickingHSLColor || store.isPickingTargetColor
                            if store.activeBrushTool == 0 && !showPhotoCommanderLoupe && (anyPick || store.wbPinPoint != nil) {
                                GeometryReader { geo in
                                    let gw = max(1, geo.size.width), gh = max(1, geo.size.height)
                                    let iSz = store.previewImage?.size ?? store.proxyCIImage.flatMap { let e = $0.extent; return (e.width.isFinite && e.height.isFinite && e.width > 1 && e.height > 1) ? e.size : nil } ?? store.originalImage?.size ?? CGSize(width: gw, height: gh)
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
                                                        Text(String(format: "%.0fK", store.recipe.gc.white_balance.temperature ?? 5500.0))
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
                                                DragGesture(minimumDistance: 0, coordinateSpace: .named("PMCanvasPicker"))
                                                    .onChanged { v in
                                                        store.pickWhiteBalance(at: CGPoint(x: (v.location.x - ox) / w, y: (v.location.y - oy) / h), isDragging: true)
                                                    }
                                                    .onEnded { v in
                                                        store.pickWhiteBalance(at: CGPoint(x: (v.location.x - ox) / w, y: (v.location.y - oy) / h), isDragging: false)
                                                    }
                                            )
                                        }
                                    }
                                    .coordinateSpace(name: "PMCanvasPicker")
                                }
                            }
                        }
                        .overlay {
                            if showCropOverlay && !showBefore {
                                InteractiveCropOverlay(store: store, isPresented: $showCropOverlay, canvasPadding: isFullScreen ? 8 : 16)
                            }
                            if visualizeSpots && !showBefore {
                                Image(nsImage: makeSpotVisualizeImage(from: img))
                                    .resizable()
                                    .scaledToFit()
                                    .allowsHitTesting(false)
                            }
                            if showPhotoCommanderLoupe {
                                PhotoCommanderLoupeOverlay(image: img, isPresented: $showPhotoCommanderLoupe)
                            }
                        }
                        .padding(isFullScreen ? 8 : 16)
                }
                if activeImg == nil {
                    if let icProg = store.iCloudDownloadProgress {
                        VStack(spacing: 10) {
                            Image(systemName: "icloud.and.arrow.down")
                                .font(.system(size: 28))
                                .foregroundColor(.orange)
                            ProgressView(value: icProg, total: 1.0)
                                .progressViewStyle(.linear)
                                .frame(width: 200)
                                .tint(.orange)
                            Text(String(format: "Downloading from iCloud Photos... %.0f%%", icProg * 100))
                                .font(.caption.monospacedDigit())
                                .foregroundColor(.white.opacity(0.85))
                        }
                        .padding(20)
                        .background(.ultraThinMaterial, in: RoundedRectangle(cornerRadius: 12))
                    } else {
                        ProgressView("Loading...").foregroundColor(.gray)
                    }
                }
            }
            if showSpiritLevel {
                ZStack {
                    GeometryReader { geo in
                        let w = geo.size.width
                        let h = geo.size.height
                        Path { path in
                            for i in 1...2 {
                                let x = w * CGFloat(i) / 3.0
                                path.move(to: CGPoint(x: x, y: 0))
                                path.addLine(to: CGPoint(x: x, y: h))
                                let y = h * CGFloat(i) / 3.0
                                path.move(to: CGPoint(x: 0, y: y))
                                path.addLine(to: CGPoint(x: w, y: y))
                            }
                        }
                        .stroke(Color.white.opacity(0.45), style: StrokeStyle(lineWidth: 0.8, dash: [4, 3]))

                        Path { path in
                            path.move(to: CGPoint(x: 0, y: h * 0.5))
                            path.addLine(to: CGPoint(x: w, y: h * 0.5))
                            path.move(to: CGPoint(x: w * 0.5, y: 0))
                            path.addLine(to: CGPoint(x: w * 0.5, y: h))
                        }
                        .stroke(Color.orange.opacity(0.75), lineWidth: 1.0)
                    }
                    .allowsHitTesting(false)

                    VStack {
                        Spacer()
                        HStack(spacing: 10) {
                            Image(systemName: "level").foregroundColor(.orange)
                            Slider(value: Binding(get: { store.recipe.gc.geometry.angle }, set: { store.recipe.gc.geometry.angle = $0; store.recipe.straightenAngle = $0; DarktableEmbeddedEngine.shared.rotationDeg = $0; if abs($0) > 0.01 { DarktableEmbeddedEngine.shared.enabledModules.insert("ashift") }; store.renderPreview(isInteractive: true) }), in: -45...45) { editing in if !editing { store.renderPreview(isInteractive: false) } }.frame(width: 210).controlSize(.small)
                            Text(String(format: "%.1f°", store.recipe.gc.geometry.angle)).font(.system(size: 11, weight: .bold).monospacedDigit()).frame(width: 46)
                            Button("Auto") { store.autoStraightenHorizon() }.controlSize(.small)
                            Button("0°") { store.recipe.gc.geometry.angle = 0; store.recipe.straightenAngle = 0; store.renderPreview() }.controlSize(.small)
                            Button("Done") { showSpiritLevel = false; store.renderPreview() }.buttonStyle(.borderedProminent).tint(.orange).controlSize(.small)
                        }
                        .padding(.horizontal, 12).padding(.vertical, 7)
                        .background(.ultraThinMaterial, in: Capsule())
                        .overlay(Capsule().stroke(Color.orange.opacity(0.6), lineWidth: 1))
                        .padding(.bottom, 14)
                    }
                }
            }
            if !showSpiritLevel && !showCropOverlay && store.selectedAsset != nil && store.selectedAsset?.mediaType != .video {
                VStack {
                    Spacer()
                    HStack(spacing: 10) {
                        HStack(spacing: 3) {
                            ForEach(1...5, id: \.self) { star in
                                Button {
                                    store.setRating(store.recipe.rating == star ? 0 : star)
                                } label: {
                                    Image(systemName: store.recipe.rating >= star ? "star.fill" : "star")
                                        .font(.system(size: 11))
                                        .foregroundColor(store.recipe.rating >= star ? .orange : .secondary)
                                }.buttonStyle(.plain)
                            }
                        }
                        Divider().frame(height: 12)
                        Button { store.toggleReject() } label: {
                            Image(systemName: store.recipe.isRejected ? "xmark.circle.fill" : "xmark.circle")
                                .font(.system(size: 12))
                                .foregroundColor(store.recipe.isRejected ? .red : .secondary)
                        }.buttonStyle(.plain).help("Reject (9)")
                        Button { store.toggleFavorite() } label: {
                            Image(systemName: (store.selectedAsset.map { store.isAssetFavorite($0) } ?? false) ? "heart.fill" : "heart")
                                .font(.system(size: 11.5))
                                .foregroundColor((store.selectedAsset.map { store.isAssetFavorite($0) } ?? false) ? .red : .secondary)
                        }.buttonStyle(.plain).help("Favorite (.)")
                        Divider().frame(height: 12)
                        Button { showBefore.toggle(); if showBefore { splitCompare = false } } label: {
                            Text("Before").font(.system(size: 10.5, weight: .semibold))
                                .foregroundColor(showBefore ? .orange : .primary)
                        }.buttonStyle(.plain).help("Before / After (\\)")
                        Button { splitCompare.toggle(); if splitCompare { showBefore = false } } label: {
                            Image(systemName: "square.split.2x1").font(.system(size: 11.5))
                                .foregroundColor(splitCompare ? .orange : .primary)
                        }.buttonStyle(.plain).help("Split Compare")
                        Button {
                            isLoupeZoom.toggle()
                            if let mr = store.metalRenderer {
                                if let v = mr.mtkView as? InteractiveMetalMTKView {
                                    v.setZoom(isLoupeZoom ? 2.5 : 1.0, notify: false)
                                } else {
                                    mr.zoomScale = isLoupeZoom ? 2.5 : 1.0
                                    mr.panOffset = .zero
                                }
                            }
                        } label: {
                            Text(isLoupeZoom ? "Fit" : "1:1").font(.system(size: 10.5, weight: .bold, design: .monospaced))
                                .foregroundColor(isLoupeZoom ? .orange : .primary)
                        }.buttonStyle(.plain).help("Toggle 1:1 Zoom (Z)")
                    }
                    .padding(.horizontal, 14).padding(.vertical, 6)
                    .background(.ultraThinMaterial, in: Capsule())
                    .overlay(Capsule().stroke(Color.white.opacity(0.14), lineWidth: 0.8))
                    .shadow(color: .black.opacity(0.35), radius: 8, y: 3)
                    .padding(.bottom, 12)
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
                    Button("Purge in Apple Photos...", role: .destructive) {
                        if let url = URL(string: "photos://") { NSWorkspace.shared.open(url) }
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

    private func launchSavedSlideshow(_ proj: SavedSlideshowProject) {
        let latest = slideshowStore.projects.first(where: { $0.id == proj.id }) ?? proj
        let res = PHAsset.fetchAssets(withLocalIdentifiers: latest.assetIDs, options: nil)
        var byID: [String: PHAsset] = [:]
        res.enumerateObjects { a, _, _ in byID[a.localIdentifier] = a }
        activeSavedSlideshow = latest
        slideshowResolvedAssets = latest.assetIDs.compactMap { byID[$0] }
        customSlideshowTitle = latest.title
        showSlideshowStudioSheet = true
    }

    private func savedSlideshowRow(_ proj: SavedSlideshowProject, depth: Int) -> some View {
        let isSelected: Bool = (store.selectedAlbumID == proj.id)
        let isDropHover: Bool = (hoveredDropID == proj.id)
        let bgFill: Color = isDropHover
            ? Color(red: 0.24, green: 0.62, blue: 0.98).opacity(0.30)
            : (isSelected ? Color.white.opacity(0.16) : Color.clear)
        return HStack(spacing: 6) {
            Spacer().frame(width: 12)
            Image(systemName: "play.rectangle.fill")
                .font(.system(size: 13, weight: .semibold)).foregroundColor(.orange).frame(width: 22)
            Text(proj.title)
                .font(.system(size: 13, weight: isSelected ? .medium : .regular)).lineLimit(1).foregroundColor(.white.opacity(0.92))
            Spacer()
            Text("\(proj.assetIDs.count)").font(.system(size: 10.5).monospacedDigit()).foregroundColor(.secondary)
        }
        .padding(.vertical, 5)
        .padding(.horizontal, 8)
        .padding(.leading, CGFloat(depth * 14))
        .background(RoundedRectangle(cornerRadius: 8).fill(bgFill))
        .overlay(RoundedRectangle(cornerRadius: 6).stroke(isDropHover ? Color.orange : Color.clear, lineWidth: 1.5))
        .contentShape(Rectangle())
        .onTapGesture(count: 2) {
            launchSavedSlideshow(proj)
        }
        .onTapGesture(count: 1) {
            isEditing = false
            activeTab = 0
            store.selectedAlbumID = proj.id
        }
        .onDrop(of: [.plainText, .utf8PlainText], isTargeted: Binding(
            get: { hoveredDropID == proj.id },
            set: { hoveredDropID = $0 ? proj.id : (hoveredDropID == proj.id ? nil : hoveredDropID) }
        )) { providers in
            return handleDrop(providers, onto: proj.id)
        }
        .onDrag {
            return NSItemProvider(object: ("SIDEBAR:" + proj.id) as NSString)
        }
        .contextMenu {
            Button("Play Slideshow") { launchSavedSlideshow(proj) }
            Button("Add Selected Photos Here") {
                let added = slideshowStore.addAssets(withIDs: store.resolvedKeywordTargetIDs(), toSlideshowID: proj.id)
                if store.selectedAlbumID == proj.id { store.loadAssets() }
                store.statusText = added > 0 ? "Added \(added) photo(s) to '\(proj.title)' ✓" : "Photos already in '\(proj.title)'"
            }
            Button("Rename...") {
                renamingSlideshow = proj
                slideshowRenameDraft = proj.title
            }
            Divider()
            Button("Delete Slideshow", role: .destructive) {
                if store.selectedAlbumID == proj.id { store.selectedAlbumID = "ALL_PHOTOS" }
                slideshowStore.delete(id: proj.id)
            }
        }
    }

    var visibleTreeRows: [SidebarNode] {
        var result: [SidebarNode] = []
        func walk(_ nodes: [SidebarNode], depth: Int) {
            for var node in nodes {
                node.depth = depth
                result.append(node)
                let hasKids = !(node.children?.isEmpty ?? true)
                if (node.isFolder || hasKids) && expandedFolderIDs.contains(node.id), let kids = node.children {
                    walk(kids, depth: depth + 1)
                }
            }
        }
        walk(store.albumTree, depth: 0)
        return result
    }

    func sidebarRow(id: String, title: String, icon: String, isFolder: Bool, depth: Int, hasChildren: Bool = false) -> some View {
        let isSelected = (id == "OTHER_MAP") ? (activeTab == 1) : (activeTab == 0 && store.selectedAlbumID == id)
        let isDropHover = (hoveredDropID == id)
        return HStack(spacing: 6) {
            if isFolder || hasChildren {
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
            if id == "OTHER_MAP" {
                isEditing = false
                activeTab = 1
                return
            }
            if activeTab != 0 { activeTab = 0 }
            if isFolder || hasChildren {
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
                Button("New Smart Album Inside") { editingSmartAlbumID = nil; targetParentFolderID = id; newItemTitle = ""; createSheetMode = 3 }
                Button("New Slideshow Inside...") {
                    store.selectedAlbumID = id
                    store.loadAssets()
                    slideshowTargetFolderID = id
                    newSlideshowDraft = "\(title) Slideshow"
                    showNewSlideshowPrompt = true
                }
                Divider()
            } else if id != "ALL_PHOTOS" && id != "RECENTLY_DELETED" {
                Button("New Slideshow Inside...") {
                    store.selectedAlbumID = id
                    store.loadAssets()
                    expandedFolderIDs.insert(id)
                    slideshowTargetFolderID = id
                    newSlideshowDraft = "\(title) Slideshow"
                    showNewSlideshowPrompt = true
                }
                Button("Play Slideshow") {
                    store.selectedAlbumID = id
                    store.loadAssets()
                    DispatchQueue.main.asyncAfter(deadline: .now() + 0.25) {
                        showSlideshowStudioSheet = true
                    }
                }
                Button("Add Selected Photos Here") { store.addSelectedPhotos(toAlbumID: id) }
                Button("New Smart Album Inside This Album") {
                    DispatchQueue.main.async {
                        expandedFolderIDs.insert(id)
                        targetParentFolderID = id
                        newItemTitle = ""
                        createSheetMode = 3
                    }
                }
                Button("New Smart Album in Same Folder") {
                    func findParent(of target: String, in nodes: [SidebarNode]) -> String? {
                        for n in nodes where n.isFolder {
                            if let kids = n.children {
                                if kids.contains(where: { $0.id == target }) { return n.id }
                                if let sub = findParent(of: target, in: kids) { return sub }
                            }
                        }
                        return nil
                    }
                    targetParentFolderID = findParent(of: id, in: store.albumTree)
                    newItemTitle = ""
                    createSheetMode = 3
                }
                Divider()
            }
            if id != "ALL_PHOTOS" && id != "RECENTLY_DELETED" && (!id.hasPrefix("SMART_") || id.hasPrefix("SMART_CUSTOM_") || store.loadCustomSmartAlbums().contains(where: { $0.id == id })) {
                Button("Rename...") {
                    DispatchQueue.main.async {
                        renameText = title
                        renameTargetID = id
                    }
                }
                Button("Delete...", role: .destructive) {
                    DispatchQueue.main.async {
                        deleteTarget = DeleteItem(id: id, title: title, isFolder: isFolder)
                    }
                }
                Divider()
            }
            Button("Import Photos / Folders Here...") { store.selectedAlbumID = id; store.importFilesFromPanel() }
            Divider()
            Button("New Top-Level Folder") { targetParentFolderID = nil; newItemTitle = ""; createSheetMode = 1 }
            Button("New Top-Level Album") { targetParentFolderID = nil; newItemTitle = ""; createSheetMode = 2 }
            Button("New Smart Album") { editingSmartAlbumID = nil; targetParentFolderID = nil; newItemTitle = ""; createSheetMode = 3 }
            if id.hasPrefix("SMART_") && !id.hasPrefix("SMART_APPLE_") {
                Divider()
                if store.loadCustomSmartAlbums().contains(where: { $0.id == id }) {
                    Button("Edit Smart Album...") {
                        DispatchQueue.main.async {
                            editingSmartAlbumID = id
                            targetParentFolderID = nil
                            createSheetMode = 3
                        }
                    }
                }
                Button("Delete Smart Album", role: .destructive) {
                    DispatchQueue.main.async { store.deleteCustomSmartAlbum(id: id) }
                }
            }
        }
    }

    func handleDrop(_ providers: [NSItemProvider], onto collectionID: String) -> Bool {
        var fileURLs: [URL] = []
        var rawStrings: [String] = []
        let group = DispatchGroup()
        for p in providers {
            if p.canLoadObject(ofClass: URL.self) {
                group.enter()
                _ = p.loadObject(ofClass: URL.self) { url, _ in
                    DispatchQueue.main.async { if let url { fileURLs.append(url) }; group.leave() }
                }
            } else if p.hasItemConformingToTypeIdentifier(UTType.fileURL.identifier) {
                group.enter()
                p.loadDataRepresentation(forTypeIdentifier: UTType.fileURL.identifier) { data, _ in
                    let url = data.flatMap { URL(dataRepresentation: $0, relativeTo: nil) }
                    DispatchQueue.main.async { if let url { fileURLs.append(url) }; group.leave() }
                }
            } else if p.canLoadObject(ofClass: NSString.self) {
                group.enter()
                _ = p.loadObject(ofClass: NSString.self) { obj, _ in
                    DispatchQueue.main.async { if let s = obj as? String { rawStrings.append(s) }; group.leave() }
                }
            } else if p.hasItemConformingToTypeIdentifier(UTType.plainText.identifier) {
                group.enter()
                p.loadDataRepresentation(forTypeIdentifier: UTType.plainText.identifier) { data, _ in
                    let str = data.flatMap { String(data: $0, encoding: .utf8) }
                    DispatchQueue.main.async { if let str { rawStrings.append(str) }; group.leave() }
                }
            } else if p.hasItemConformingToTypeIdentifier(UTType.utf8PlainText.identifier) {
                group.enter()
                p.loadDataRepresentation(forTypeIdentifier: UTType.utf8PlainText.identifier) { data, _ in
                    let str = data.flatMap { String(data: $0, encoding: .utf8) }
                    DispatchQueue.main.async { if let str { rawStrings.append(str) }; group.leave() }
                }
            }
        }
        group.notify(queue: .main) {
            let assetIDs = rawStrings
                .flatMap { $0.components(separatedBy: CharacterSet.newlines) }
                .flatMap { $0.split(separator: ",").map(String.init) }
                .map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }
                .filter { !$0.isEmpty }
            if !fileURLs.isEmpty {
                store.importURLs(fileURLs, targetCollectionID: collectionID)
            } else if let sidebarRaw = rawStrings.first(where: { $0.hasPrefix("SIDEBAR:") }) {
                let srcIDs = sidebarRaw
                    .dropFirst("SIDEBAR:".count)
                    .split(separator: ",")
                    .map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }
                    .filter { !$0.isEmpty }
                let hasSmart = srcIDs.contains(where: { $0.hasPrefix("SMART_") || $0.hasPrefix("SLIDESHOW_") })
                var destFolderID: String? = nil
                if collectionID == "ROOT_FOLDERS" {
                    destFolderID = nil
                } else if store.isFolderID(collectionID) || (hasSmart && !collectionID.hasPrefix("SMART_") && !collectionID.hasPrefix("SLIDESHOW_") && collectionID != "ALL_PHOTOS" && collectionID != "RECENTLY_DELETED") {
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
                for sid in srcIDs where sid.hasPrefix("SLIDESHOW_") { slideshowStore.moveToFolder(id: sid, folderID: destFolderID) }
                store.moveCollections(sourceIDs: srcIDs.filter { !$0.hasPrefix("SLIDESHOW_") }, toFolderID: destFolderID)
                if let fid = destFolderID { expandedFolderIDs.insert(fid) }
            } else if !assetIDs.isEmpty || !store.draggingAssetIDs.isEmpty {
                let droppedIDs = assetIDs
                let finalIDs = !store.draggingAssetIDs.isEmpty ? store.draggingAssetIDs : droppedIDs
                store.draggingAssetIDs = []
                guard !finalIDs.isEmpty else { return }
                if store.isFolderID(collectionID) {
                    store.selectedAssetIDs = Set(finalIDs)
                    targetParentFolderID = collectionID
                    newItemTitle = ""
                    createSheetMode = 2
                } else if collectionID.hasPrefix("SLIDESHOW_") {
                    let added = slideshowStore.addAssets(withIDs: finalIDs, toSlideshowID: collectionID)
                    if store.selectedAlbumID == collectionID { store.loadAssets() }
                    let sTitle = slideshowStore.projects.first(where: { $0.id == collectionID })?.title ?? "Slideshow"
                    store.statusText = added > 0 ? "Added \(added) photo(s) to '\(sTitle)' ✓" : "Photos already in '\(sTitle)'"
                } else if !collectionID.hasPrefix("SMART_") && collectionID != "ALL_PHOTOS" && collectionID != "RECENTLY_DELETED" {
                    store.addAssets(withIDs: finalIDs, toAlbumID: collectionID)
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
                    Button(action: { stepPhoto(-1) }) { Image(systemName: "chevron.left") }.controlSize(.small)
                    Button(action: { stepPhoto(1) }) { Image(systemName: "chevron.right") }.controlSize(.small)
                }
                Divider().frame(height: 14)
                if isEditing {
                    Button(action: { store.autoEnhance() }) { Label("Auto", systemImage: "wand.and.stars").font(.system(size: 11, weight: .medium)) }.controlSize(.small).help("Auto Enhance")
                    Button(action: { showCropOverlay = false; showSpiritLevel.toggle() }) { Label("Level", systemImage: "level").font(.system(size: 11, weight: .medium)).foregroundColor(showSpiritLevel ? .orange : .primary) }.controlSize(.small).help("Level & Straighten Grid")
                    Button(action: { store.activeBrushTool = 0; store.customCanvasPicker = .none; showCropOverlay.toggle() }) { Image(systemName: "crop").foregroundColor(showCropOverlay ? .orange : .primary) }.controlSize(.small).help("Crop & Straighten (C)")
                    Button(action: { store.rotate90CCW() }) { Image(systemName: "rotate.left") }.controlSize(.small).help("Rotate Left (⌘R)")
                    Button(action: { store.rotate90CW() }) { Image(systemName: "rotate.right") }.controlSize(.small).help("Rotate Right (⌥⌘R)")
                    Button(action: { store.flipHorizontal() }) { Image(systemName: "arrow.left.and.right.righttriangle.left.righttriangle.right").foregroundColor(store.recipe.flipH ? .orange : .primary) }.controlSize(.small).help("Flip Horizontal")
                    Button(action: { store.runRawForgeDenoise() }) { Label("AI Denoise", systemImage: "sparkles").font(.system(size: 11, weight: .medium)) }.controlSize(.small).help("Neural Engine AI Denoise")
                    Button(action: {
                        if store.recipe.spots.isEmpty {
                            store.autoRemoveSensorDust(sensitivity: store.autoSpotSensitivity)
                            store.showSpotPins = true
                        } else {
                            store.showSpotPins.toggle()
                        }
                    }) {
                        Label(store.recipe.spots.isEmpty ? "Auto Spot" : "Spots (\(store.recipe.spots.count))", systemImage: "bandage")
                            .font(.system(size: 11, weight: .medium))
                            .foregroundColor(store.recipe.spots.isEmpty ? .primary : .orange)
                    }.controlSize(.small).help("Auto Detect Sensor Dust / Toggle Spot Pins")
                    Divider().frame(height: 14)
                    Button(action: { showBefore.toggle(); if showBefore { splitCompare = false } }) { Image(systemName: "rectangle.on.rectangle").foregroundColor(showBefore ? .orange : .primary) }.controlSize(.small).help("Before / After (\\)")
                    Button(action: { splitCompare.toggle(); if splitCompare { showBefore = false } }) { Image(systemName: "square.split.2x1").foregroundColor(splitCompare ? .orange : .primary) }.controlSize(.small).help("Split Compare")
                    Button(action: { showPhotoCommanderLoupe.toggle() }) { Image(systemName: "loupe").foregroundColor(showPhotoCommanderLoupe ? .orange : .primary) }.controlSize(.small).help("Loupe (L)")
                    HStack(spacing: 4) {
                        Button(action: {
                            store.canvasZoom = 1.0
                            isLoupeZoom = false
                            if let v = store.metalRenderer?.mtkView as? InteractiveMetalMTKView { v.setZoom(1.0, notify: false) }
                        }) {
                            Image(systemName: "minus.magnifyingglass").font(.system(size: 10.5)).foregroundColor(store.canvasZoom > 1.01 ? .orange : .secondary)
                        }.buttonStyle(.plain).help("Fit to Window (100%)")
                        Slider(value: Binding(
                            get: { Double(store.canvasZoom) },
                            set: { val in
                                let z = CGFloat(val)
                                store.canvasZoom = z
                                isLoupeZoom = (z > 1.001)
                                if let v = store.metalRenderer?.mtkView as? InteractiveMetalMTKView {
                                    v.setZoom(z, notify: false)
                                } else if let mr = store.metalRenderer {
                                    mr.zoomScale = z
                                    if z <= 1.001 { mr.panOffset = .zero }
                                    mr.mtkView?.needsDisplay = true
                                    mr.mtkView?.draw()
                                }
                            }
                        ), in: 1.0...8.0)
                        .frame(width: 90)
                        .controlSize(.mini)
                        .help("Zoom Canvas (100% – 800%)")
                        Text("\(Int((store.canvasZoom * 100).rounded()))%")
                            .font(.system(size: 10, weight: .semibold).monospacedDigit())
                            .foregroundColor(store.canvasZoom > 1.01 ? .orange : .secondary)
                            .frame(width: 34, alignment: .trailing)
                    }
                    Button(action: { store.shareSelectedAssets() }) { Image(systemName: "square.and.arrow.up") }.controlSize(.small).help("Share / Export")
                } else {
                    Button(action: { store.rotate90CCW() }) { Image(systemName: "rotate.left") }.controlSize(.small).help("Rotate Left (⌘R)")
                    Button(action: { store.rotate90CW() }) { Image(systemName: "rotate.right") }.controlSize(.small).help("Rotate Right (⌥⌘R)")
                    Button(action: { store.shareSelectedAssets() }) { Image(systemName: "square.and.arrow.up") }.controlSize(.small)
                }
                Button(action: { store.toggleFavorite() }) { Image(systemName: (store.selectedAsset.map { store.isAssetFavorite($0) } ?? false) ? "heart.fill" : "heart").foregroundColor((store.selectedAsset.map { store.isAssetFavorite($0) } ?? false) ? .red : .primary) }.controlSize(.small)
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

            Spacer()
            if isEditing {
                Button(action: { store.showExportDialog() }) {
                    Label("Export", systemImage: "square.and.arrow.up")
                        .font(.system(size: 11, weight: .semibold))
                }
                .buttonStyle(.borderedProminent).tint(.orange).controlSize(.small)
                .help("Export Master / Formatted Image (⇧⌘E)")
            } else {
                HStack(spacing: 6) {
                    Image(systemName: "photo").font(.caption2).foregroundColor(.secondary)
                    Slider(value: $thumbSize, in: 80...260).frame(width: 85).controlSize(.mini)
                    Picker("Rating", selection: $minRatingFilter) {
                        Text("All Ratings").tag(0); Text("★ or better").tag(1); Text("★★ or better").tag(2); Text("★★★ or better").tag(3); Text("★★★★ or better").tag(4); Text("★★★★★").tag(5)
                    }.pickerStyle(.menu).frame(width: 110).controlSize(.small)
                }
            }
        }
        .padding(.horizontal, 10).padding(.vertical, 5).background(appearanceMode == 2 ? Color(nsColor: .windowBackgroundColor) : Color(white: 0.14))
        .overlay(Rectangle().fill(Color.white.opacity(0.12)).frame(height: 1), alignment: .top)
        .overlay(Rectangle().fill(Color.white.opacity(0.12)).frame(height: 1), alignment: .bottom)
    }
    private var filmstripWindowAssets: [PHAsset] {
        filmstripWindow(from: gridSource)
    }

    /// 160-item window around the selection. Identity check first avoids an ObjC
    /// `localIdentifier` call for every asset when walking a large album.
    private func filmstripWindow(from all: [PHAsset]) -> [PHAsset] {
        guard all.count > 160 else { return all }
        guard let cur = store.selectedAsset else { return Array(all.prefix(160)) }
        let curID = cur.localIdentifier
        let idx = all.firstIndex(where: { $0 === cur || $0.localIdentifier == curID })
            ?? 0
        let lo = max(0, idx - 80)
        let hi = min(all.count, lo + 160)
        return Array(all[lo..<hi])
    }

    var apertureFilmstripView: some View {
        let stripAssets = (store.loadedGridAlbumID == store.selectedAlbumID)
            ? filmstripWindow(from: gridSource) : []
        return Group {
            // Show filmstrip only when the loaded list belongs to the selected album.
            // During an album switch (or before load) render nothing so the previous
            // album's last image cannot linger in memory/on screen.
            if store.loadedGridAlbumID == store.selectedAlbumID {
                NativeFilmstripView(
                    assets: stripAssets,
                    listRevision: store.gridListRevision,
                    store: store,
                    selectedID: store.selectedAsset?.localIdentifier ?? ""
                )
                // Force a brand-new NSScrollView/NSCollectionView (and coordinator) on every album
                // switch or list rebuild. No reused cell, cached NSImageView pixels, scroll offset, or
                // in-flight PhotoKit thumbnail request from the outgoing album can survive.
                .id("filmstrip-\(store.selectedAlbumID)-\(store.loadedGridAlbumID)")
            } else {
                Color.clear
                    .id("filmstrip-empty-\(store.selectedAlbumID)-\(store.gridListRevision)")
            }
        }
        .frame(height: showFilmstrip ? 108 : 0)
        .opacity(showFilmstrip ? 1 : 0)
        .clipped()
        .allowsHitTesting(showFilmstrip)
        .background(appearanceMode == 2 ? Color(nsColor: .controlBackgroundColor) : Color(white: 0.09))
    }
    var apertureBottomStrip: some View {
        HStack(spacing: 12) {
            HStack(spacing: 8) {
                Button {
                    showFilmstrip.toggle()
                } label: {
                    HStack(spacing: 4) {
                        Image(systemName: "film").font(.system(size: 10.5))
                        Text("Filmstrip").font(.system(size: 10.5, weight: .medium))
                        Image(systemName: showFilmstrip ? "chevron.down" : "chevron.up")
                            .font(.system(size: 8.5, weight: .bold))
                    }
                    .foregroundColor(showFilmstrip ? .orange : .secondary)
                    .padding(.horizontal, 7).padding(.vertical, 2.5)
                    .background(Color.white.opacity(showFilmstrip ? 0.10 : 0.05), in: Capsule())
                }
                .buttonStyle(.plain)
                .help(showFilmstrip ? "Collapse Filmstrip" : "Expand Filmstrip")

                Divider().frame(height: 12)

                if !isEditing && activeTab == 0 {
                    HStack(spacing: 5) {
                        Button(action: { thumbSize = max(65, thumbSize - 20) }) {
                            Image(systemName: "photo").font(.system(size: 9.5)).foregroundColor(.secondary)
                        }.buttonStyle(.plain).help("Smaller Thumbnails / More Photos (⌘-)")
                        Slider(value: $thumbSize, in: 65...320)
                            .frame(width: 95)
                            .controlSize(.mini)
                            .help("Grid Thumbnail Size (More ↔ Fewer Photos)")
                        Button(action: { thumbSize = min(320, thumbSize + 20) }) {
                            Image(systemName: "photo").font(.system(size: 13)).foregroundColor(.secondary)
                        }.buttonStyle(.plain).help("Larger Thumbnails / Fewer Photos (⌘+)")
                    }
                    Divider().frame(height: 12)
                }

                HStack(spacing: 5) {
                    Image(systemName: "externaldrive.badge.checkmark").foregroundColor(.green).font(.caption)
                    Text("Library: \(LibraryStore.systemLibraryDisplayName)").font(.system(size: 10.5, weight: .medium)).foregroundColor(.secondary)
                }
            }
            Spacer()
            if isEditing {
                HStack(spacing: 8) {
                    if store.exifInfo.camera != "—" {
                        Text(store.exifInfo.camera).font(.system(size: 10.5, weight: .medium)).foregroundColor(.secondary)
                    }
                    if store.exifInfo.lens != "—" {
                        Text("·").foregroundColor(.secondary.opacity(0.5))
                        Text(store.exifInfo.lens).font(.system(size: 10.5)).foregroundColor(.secondary).lineLimit(1)
                    }
                    if store.exifInfo.settings != "—" {
                        Text("·").foregroundColor(.secondary.opacity(0.5))
                        Text(store.exifInfo.settings).font(.system(size: 10.5, design: .monospaced)).foregroundColor(.orange.opacity(0.9))
                    }
                }
            } else {
                HStack(spacing: 6) {
                    Button(action: { store.toggleReject() }) { Image(systemName: store.recipe.isRejected ? "xmark.circle.fill" : "xmark.circle").foregroundColor(store.recipe.isRejected ? .red : .secondary) }.buttonStyle(.plain).help("Reject (9)")
                    Button(action: { store.setRating(max(0, store.recipe.rating - 1)) }) { Image(systemName: "minus.circle").foregroundColor(.secondary) }.buttonStyle(.plain).help("Decrease Rating")
                    ForEach(1...5, id: \.self) { star in
                        Button(action: { store.setRating(store.recipe.rating == star ? 0 : star) }) { Image(systemName: store.recipe.rating >= star ? "star.fill" : "star").font(.system(size: 12)).foregroundColor(store.recipe.rating >= star ? .orange : .secondary) }.buttonStyle(.plain).help("Rate \(star) Star(s)")
                    }
                    Button(action: { store.setRating(min(5, store.recipe.rating + 1)) }) { Image(systemName: "plus.circle").foregroundColor(.secondary) }.buttonStyle(.plain).help("Increase Rating")
                    Divider().frame(height: 12).padding(.horizontal, 4)
                    Button(action: { store.toggleFavorite() }) { Image(systemName: (store.selectedAsset.map { store.isAssetFavorite($0) } ?? false) ? "heart.circle.fill" : "heart.circle").font(.system(size: 13)).foregroundColor((store.selectedAsset.map { store.isAssetFavorite($0) } ?? false) ? .red : .secondary) }.buttonStyle(.plain).help("Favorite (.)")
                }
            }
            Spacer()
            HStack(spacing: 8) {
                if let pp = store.panoramaProgress {
                    ProgressView(value: min(1.0, max(0.0, pp)), total: 1.0)
                        .progressViewStyle(.linear)
                        .frame(width: 120)
                        .tint(.orange)
                    Text("\(Int((min(1.0, max(0.0, pp)) * 100).rounded()))%")
                        .font(.system(size: 10.5, weight: .bold).monospacedDigit())
                        .foregroundColor(.orange)
                } else if let dp = store.dustProgress {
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
        let list = gridSource
        guard let cur = store.selectedAsset else { return }
        let curID = cur.localIdentifier
        guard let idx = list.firstIndex(where: { $0 === cur || $0.localIdentifier == curID }) else { return }
        let n = idx + d
        if n >= 0 && n < list.count { store.isAllSelected = false; store.selectedAssetIDs = [list[n].localIdentifier]; store.selectAsset(list[n]) }
    }
    func toggleFullScreen() {
        isFullScreen.toggle()
        if let w = NSApp.keyWindow, w.styleMask.contains(.fullScreen) != isFullScreen { w.toggleFullScreen(nil) }
    }
}


private func pmImageToken(_ img: NSImage?) -> String {
    // Never pay for a TIFF encode on the normal scrolling/switching path.
    guard UserDefaults.standard.bool(forKey: "pcDebugDAM") else { return "off" }
    guard let img, let data = img.tiffRepresentation else { return "nil" }
    return String(data.hashValue & 0xffffff, radix: 16)
}

@MainActor
final class FilmstripCellItem: NSCollectionViewItem {
    static let reuseID = NSUserInterfaceItemIdentifier("FilmstripCellItem")
    private let card = NSView()
    private let iv = NSImageView()
    private var assetID = ""
    private var currentAsset: PHAsset?
    private weak var currentStore: LibraryStore?
    private var currentIsSelected = false
    private var reqID: PHImageRequestID = PHInvalidImageRequestID
    private var obs: NSObjectProtocol?

    override func loadView() {
        let root = NSView(frame: NSRect(x: 0, y: 0, width: 112, height: 88))
        card.wantsLayer = true
        card.layer?.cornerRadius = 6
        card.layer?.borderWidth = 1
        card.layer?.borderColor = NSColor.white.withAlphaComponent(0.18).cgColor
        card.layer?.backgroundColor = NSColor.black.withAlphaComponent(0.35).cgColor
        card.translatesAutoresizingMaskIntoConstraints = false
        root.addSubview(card)

        iv.imageScaling = .scaleProportionallyDown
        iv.wantsLayer = true
        iv.layer?.cornerRadius = 4
        iv.layer?.masksToBounds = true
        iv.translatesAutoresizingMaskIntoConstraints = false
        card.addSubview(iv)

        NSLayoutConstraint.activate([
            card.topAnchor.constraint(equalTo: root.topAnchor, constant: 2),
            card.leadingAnchor.constraint(equalTo: root.leadingAnchor, constant: 2),
            card.trailingAnchor.constraint(equalTo: root.trailingAnchor, constant: -2),
            card.bottomAnchor.constraint(equalTo: root.bottomAnchor, constant: -2),
            iv.topAnchor.constraint(equalTo: card.topAnchor, constant: 4),
            iv.leadingAnchor.constraint(equalTo: card.leadingAnchor, constant: 4),
            iv.trailingAnchor.constraint(equalTo: card.trailingAnchor, constant: -4),
            iv.bottomAnchor.constraint(equalTo: card.bottomAnchor, constant: -4)
        ])
        self.view = root
        obs = NotificationCenter.default.addObserver(forName: NSNotification.Name("RefreshAssetThumb"), object: nil, queue: .main) { [weak self] n in
            guard let self, let id = n.object as? String, id == self.assetID else { return }
            if let img = LibraryStore.shared?.editedThumbnails[id] ?? GridThumbCache.shared.object(forKey: id as NSString) {
                self.iv.image = img
                self.iv.needsDisplay = true
            } else if let a = self.currentAsset, let st = self.currentStore {
                self.iv.image = nil
                self.configure(asset: a, store: st, isSelected: self.currentIsSelected)
            }
        }
    }

    deinit { if let obs { NotificationCenter.default.removeObserver(obs) } }

    override func prepareForReuse() {
        super.prepareForReuse()
        clearImage()
    }

    func clearImage() {
        if reqID != PHInvalidImageRequestID { PHImageManager.default().cancelImageRequest(reqID); reqID = PHInvalidImageRequestID }
        if !assetID.isEmpty { pmDAMLog("cell clear prev=\(assetID) token=\(pmImageToken(iv.image))") }
        iv.image = nil; assetID = ""; currentAsset = nil; currentStore = nil; currentIsSelected = false
    }

    func configure(asset: PHAsset, store: LibraryStore, isSelected: Bool) {
        let id = asset.localIdentifier
        currentAsset = asset; currentStore = store; currentIsSelected = isSelected
        let changed = (assetID != id)
        if changed {
            if reqID != PHInvalidImageRequestID { PHImageManager.default().cancelImageRequest(reqID); reqID = PHInvalidImageRequestID }
            iv.image = nil
            assetID = id
        }
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        card.layer?.borderWidth = isSelected ? 3.5 : 1.0
        card.layer?.borderColor = (isSelected ? NSColor.systemOrange : NSColor.white.withAlphaComponent(0.18)).cgColor
        card.layer?.backgroundColor = (isSelected ? NSColor.systemOrange.withAlphaComponent(0.45) : NSColor.black.withAlphaComponent(0.35)).cgColor
        iv.layer?.borderWidth = isSelected ? 2.0 : 0.0
        iv.layer?.borderColor = (isSelected ? NSColor.systemOrange : NSColor.clear).cgColor
        view.alphaValue = isSelected ? 1.0 : 0.72
        CATransaction.commit()

        if let edited = store.editedThumbnails[id] { if edited.size.width > 4 && edited.size.height > 4 { if iv.image !== edited { iv.image = edited }; pmDAMLog("cell id=\(id) src=edited token=\(pmImageToken(iv.image))"); return } }
        if let cached = GridThumbCache.shared.object(forKey: id as NSString) { if iv.image !== cached { iv.image = cached }; pmDAMLog("cell id=\(id) src=cache token=\(pmImageToken(iv.image))"); return }
        guard changed || iv.image == nil else { return }
        pmDAMLog("cell id=\(id) src=photoKit token=\(pmImageToken(iv.image))")

        let opts = PHImageRequestOptions()
        opts.deliveryMode = .opportunistic
        opts.resizeMode = .exact
        opts.isNetworkAccessAllowed = true
        reqID = PHImageManager.default().requestImage(for: asset, targetSize: CGSize(width: 240, height: 240), contentMode: .aspectFit, options: opts) { [weak self] im, info in
            guard let self, let im, self.assetID == id else { return }
            if (info?[PHImageResultIsDegradedKey] as? Bool) ?? false {
                if self.iv.image == nil { self.iv.image = im }
                return
            }
            if let edited = LibraryStore.shared?.editedThumbnails[id], edited.size.width > 4 && edited.size.height > 4 {
                if self.iv.image !== edited { self.iv.image = edited; self.iv.needsDisplay = true }
                return
            }
            GridThumbCache.shared.setObject(im, forKey: id as NSString)
            self.iv.image = im
        }
    }
}

final class FilmstripCollectionView: NSCollectionView {
    var onSelectAsset: ((PHAsset) -> Void)?
    var assetAtIndexPath: ((IndexPath) -> PHAsset?)?
    override func mouseDown(with event: NSEvent) {
        let pt = convert(event.locationInWindow, from: nil)
        if let ip = indexPathForItem(at: pt), let asset = assetAtIndexPath?(ip) {
            onSelectAsset?(asset)
            return
        }
        super.mouseDown(with: event)
    }
}

struct NativeFilmstripView: NSViewRepresentable {
    let assets: [PHAsset]
    let listRevision: Int
    @ObservedObject var store: LibraryStore
    let selectedID: String

    func makeCoordinator() -> Coordinator { Coordinator(parent: self) }

    func makeNSView(context: Context) -> NSScrollView {
        let scroll = NSScrollView()
        scroll.hasHorizontalScroller = true
        scroll.hasVerticalScroller = false
        scroll.drawsBackground = false
        scroll.automaticallyAdjustsContentInsets = false
        scroll.contentInsets = NSEdgeInsets(top: 6, left: 10, bottom: 6, right: 10)

        let layout = NSCollectionViewFlowLayout()
        layout.scrollDirection = .horizontal
        layout.minimumInteritemSpacing = 6
        layout.minimumLineSpacing = 6
        layout.itemSize = NSSize(width: 112, height: 88)

        let cv = FilmstripCollectionView()
        cv.collectionViewLayout = layout
        cv.backgroundColors = [.clear]
        cv.isSelectable = false
        cv.register(FilmstripCellItem.self, forItemWithIdentifier: FilmstripCellItem.reuseID)
        cv.dataSource = context.coordinator
        cv.delegate = context.coordinator
        cv.assetAtIndexPath = { [weak c = context.coordinator] ip in
            guard let c, ip.item >= 0, ip.item < c.assets.count else { return nil }
            return c.assets[ip.item]
        }
        cv.onSelectAsset = { [weak c = context.coordinator] asset in
            guard let c, c.parent.store.selectedAsset?.localIdentifier != asset.localIdentifier else { return }
            c.lastClickedID = asset.localIdentifier
            c.parent.store.isAllSelected = false
            c.parent.store.selectedAssetIDs = [asset.localIdentifier]
            c.parent.store.selectAsset(asset)
        }
        scroll.documentView = cv
        context.coordinator.collectionView = cv
        return scroll
    }

    func updateNSView(_ scroll: NSScrollView, context: Context) {
        let coord = context.coordinator
        coord.parent = self
        guard let cv = coord.collectionView else { return }

        // Hard guard: never render a list that does not belong to the currently selected album.
        let safeAssets = (store.loadedGridAlbumID == store.selectedAlbumID) ? assets : []
        let safeIDs = safeAssets.map(\.localIdentifier)
        let oldIDs = coord.assetIDs
        let newIDs = safeIDs
        let listChanged = oldIDs != newIDs
        let albumChanged = coord.lastRevision != listRevision
        let sizeChanged = coord.lastLayoutSize != cv.bounds.size
        coord.lastLayoutSize = cv.bounds.size
        if sizeChanged { cv.collectionViewLayout?.invalidateLayout() }
        coord.lastRevision = listRevision
        coord.assets = safeAssets
        coord.assetIDs = newIDs
        if albumChanged || (safeAssets.isEmpty && !oldIDs.isEmpty) {
            pmDAMLog("filmstrip rev=\(listRevision) selAlbum=\(store.selectedAlbumID) loadedAlbum=\(store.loadedGridAlbumID) count=\(safeAssets.count) first=\(safeAssets.first?.localIdentifier ?? "-") selected=\(selectedID)")
            // A new album must never inherit the outgoing album's scroll offset, centering
            // target or cached cell pixels. Wipe them before reloadData().
            coord.lastCenteredID = ""
            coord.lastClickedID = ""
            for ip in cv.indexPathsForVisibleItems() {
                (cv.item(at: ip) as? FilmstripCellItem)?.clearImage()
            }
            scroll.contentView.scroll(to: .zero)
            scroll.reflectScrolledClipView(scroll.contentView)
        }
        if listChanged || albumChanged || sizeChanged {
            let savedX = scroll.contentView.bounds.origin.x
            cv.reloadData()
            cv.collectionViewLayout?.invalidateLayout()
            // Re-run after layout: NSCollectionView only creates/reuses the new visible cells
            // during layout, so configuring them immediately after reloadData() can miss cells
            // that still carried the previous album's pixels.
            let rev = listRevision
            DispatchQueue.main.async { [weak coord] in
                guard let coord, coord.lastRevision == rev else { return }
                cv.layoutSubtreeIfNeeded()
                if albumChanged || safeAssets.isEmpty {
                    scroll.contentView.scroll(to: .zero)
                    scroll.reflectScrolledClipView(scroll.contentView)
                } else if !oldIDs.isEmpty {
                    let maxX = max(0, cv.bounds.width - scroll.contentView.bounds.width)
                    scroll.contentView.scroll(to: NSPoint(x: min(maxX, max(0, savedX)), y: 0))
                    scroll.reflectScrolledClipView(scroll.contentView)
                }
                for ip in cv.indexPathsForVisibleItems() {
                    if let item = cv.item(at: ip) as? FilmstripCellItem {
                        if ip.item < coord.assets.count {
                            let a = coord.assets[ip.item]
                            item.configure(asset: a, store: coord.parent.store, isSelected: a.localIdentifier == coord.parent.selectedID)
                        } else {
                            item.clearImage()
                        }
                    }
                }
            }
        } else {
            for ip in cv.indexPathsForVisibleItems() {
                if let item = cv.item(at: ip) as? FilmstripCellItem {
                    if ip.item < safeAssets.count {
                        let a = safeAssets[ip.item]
                        item.configure(asset: a, store: store, isSelected: a.localIdentifier == selectedID)
                    } else {
                        item.clearImage()
                    }
                }
            }
            if !selectedID.isEmpty, let selIdx = safeIDs.firstIndex(of: selectedID) {
                let selIP = IndexPath(item: selIdx, section: 0)
                if let selItem = cv.item(at: selIP) as? FilmstripCellItem {
                    selItem.configure(asset: safeAssets[selIdx], store: store, isSelected: true)
                }
            }
        }
        if !selectedID.isEmpty && selectedID != coord.lastCenteredID, let idx = safeIDs.firstIndex(of: selectedID) {
            let wasClick = (coord.lastClickedID == selectedID)
            coord.lastCenteredID = selectedID
            coord.lastClickedID = ""
            let ip = IndexPath(item: idx, section: 0)
            DispatchQueue.main.async { [weak coord] in
                guard let coord, coord.lastRevision == listRevision else { return }
                cv.layoutSubtreeIfNeeded()
                if !wasClick && !cv.indexPathsForVisibleItems().contains(ip) {
                    cv.scrollToItems(at: [ip], scrollPosition: .centeredHorizontally)
                }
                for visIP in cv.indexPathsForVisibleItems() {
                    if let item = cv.item(at: visIP) as? FilmstripCellItem {
                        if visIP.item < coord.assets.count {
                            let a = coord.assets[visIP.item]
                            item.configure(asset: a, store: coord.parent.store, isSelected: a.localIdentifier == coord.parent.selectedID)
                        } else {
                            item.clearImage()
                        }
                    }
                }
            }
        } else if safeAssets.isEmpty {
            // No assets means no filmstrip content at all.
            for ip in cv.indexPathsForVisibleItems() {
                (cv.item(at: ip) as? FilmstripCellItem)?.clearImage()
            }
        }
    }

    @MainActor
    final class Coordinator: NSObject, NSCollectionViewDataSource, NSCollectionViewDelegateFlowLayout {
        var parent: NativeFilmstripView
        weak var collectionView: FilmstripCollectionView?
        var assets: [PHAsset] = []
        var assetIDs: [String] = []
        var lastListRev: Int = -1
        var lastRevision: Int = -1
        var lastLayoutSize: NSSize = .zero
        var lastCenteredID: String = ""
        var lastSelectedID: String = ""
        var lastClickedID: String = ""
        init(parent: NativeFilmstripView) { self.parent = parent }
        func collectionView(_ collectionView: NSCollectionView, numberOfItemsInSection section: Int) -> Int { assets.count }
        func collectionView(_ collectionView: NSCollectionView, itemForRepresentedObjectAt indexPath: IndexPath) -> NSCollectionViewItem {
            guard let item = collectionView.makeItem(withIdentifier: FilmstripCellItem.reuseID, for: indexPath) as? FilmstripCellItem else { return NSCollectionViewItem() }
            guard indexPath.item < assets.count else { return item }
            let a = assets[indexPath.item]
            item.configure(asset: a, store: parent.store, isSelected: a.localIdentifier == parent.selectedID)
            return item
        }
    }
}

@main
struct PhotoCommanderApp: App {
    @StateObject private var store = LibraryStore()
    var body: some Scene {
        WindowGroup { ContentView(store: store).frame(minWidth: 1150, minHeight: 740) }
            .windowToolbarStyle(.unified(showsTitle: false))
            .commands {
                CommandGroup(after: .appInfo) {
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
                    Divider()
                    Button("Keyword Manager...") { NotificationCenter.default.post(name: NSNotification.Name("MenuAction"), object: "keywordManager") }.keyboardShortcut("k", modifiers: .command)
                    Button("Rename Photo(s)...") { NotificationCenter.default.post(name: NSNotification.Name("MenuAction"), object: "renameSelected") }.keyboardShortcut(.return, modifiers: .command)
                    Divider()
                    Button("Copy Adjustments") { store.liftedRecipe = store.recipe; store.statusText = "Copied adjustments!" }.keyboardShortcut("c", modifiers: [.command, .shift])
                    Button("Paste Adjustments") { store.stampToSelectedAssets() }.keyboardShortcut("v", modifiers: [.command, .shift])
                    Divider()
                    Button("Hide / Unhide in Apple Photos") { store.toggleHiddenInApplePhotos() }.keyboardShortcut("h", modifiers: .command)
                    Button("Delete Selected Photos") { store.deleteSelectedAssets() }
                    Button("Delete in Apple Photos...") { store.deleteSelectedInApplePhotos() }.keyboardShortcut(.delete, modifiers: [.command, .option])
                }
                CommandMenu("Stacks") {
                    Button("Stack Selected") { store.stackSelectedAssets() }.keyboardShortcut("g", modifiers: [.command, .option])
                    Button("Unstack") { store.unstackSelectedAssets() }.keyboardShortcut("g", modifiers: [.command, .option, .shift])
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
                    Button("AI Subject Mask (Vision)") { if store.selectedAsset != nil { if store.currentMasterURL != nil { store.addGcAIMask(kind: "subject", label: "Subject") } else { store.addAIMask(type: .subject) } } }.keyboardShortcut("m", modifiers: [.command, .shift])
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
                    Button("Show / Hide AI Mask Overlay") { store.toggleRedMaskOverlay() }
                    Button("Dodge Brush (+)") { NotificationCenter.default.post(name: NSNotification.Name("MenuAction"), object: "dodgeTool") }
                    Button("Burn Brush (-)") { NotificationCenter.default.post(name: NSNotification.Name("MenuAction"), object: "burnTool") }
                    Button("Decrease Brush Size") { store.brushRadius = max(0.005, store.brushRadius - 0.01) }.keyboardShortcut("[", modifiers: [])
                    Button("Increase Brush Size") { store.brushRadius = min(0.30, store.brushRadius + 0.01) }.keyboardShortcut("]", modifiers: [])
                    Divider()
                    Button("Rate 1 Star") { store.setRating(1) }.keyboardShortcut("1", modifiers: [.command, .option])
                    Button("Rate 2 Stars") { store.setRating(2) }.keyboardShortcut("2", modifiers: [.command, .option])
                    Button("Rate 3 Stars") { store.setRating(3) }.keyboardShortcut("3", modifiers: [.command, .option])
                    Button("Rate 4 Stars") { store.setRating(4) }.keyboardShortcut("4", modifiers: [.command, .option])
                    Button("Rate 5 Stars") { store.setRating(5) }.keyboardShortcut("5", modifiers: [.command, .option])
                    Button("Clear Rating") { store.setRating(0) }.keyboardShortcut("0", modifiers: [.command, .option])

                    Button("Reject Photo (✕)") { store.toggleReject() }.keyboardShortcut("9", modifiers: [.command, .option])
                    Divider()
                    Button("Revert to Original") { store.revertToOriginal() }.keyboardShortcut("r", modifiers: [.command, .control])
                    Button("Revert to Original in Apple Photos") { store.revertSelectedToOriginalInApplePhotos() }.keyboardShortcut("r", modifiers: [.command, .option, .shift])
                }
                CommandMenu("View") {
                    Button("Library (Grid)") { NotificationCenter.default.post(name: NSNotification.Name("MenuAction"), object: "tab0") }.keyboardShortcut("1", modifiers: [.command, .option, .control])
                    Button("Grid View") { NotificationCenter.default.post(name: NSNotification.Name("MenuAction"), object: "tab0") }
                    Button("Places Map") { NotificationCenter.default.post(name: NSNotification.Name("MenuAction"), object: "tab1") }.keyboardShortcut("2", modifiers: [.command, .option, .control])
                    Button("Toggle Viewer / Grid") { NotificationCenter.default.post(name: NSNotification.Name("MenuAction"), object: "editView") }
                    Divider()
                    Button("Show / Hide Before") { NotificationCenter.default.post(name: NSNotification.Name("MenuAction"), object: "toggleBefore") }.keyboardShortcut("b", modifiers: [.command, .shift])
                    Button("Split Compare Curtain") { NotificationCenter.default.post(name: NSNotification.Name("MenuAction"), object: "toggleSplit") }.keyboardShortcut("\\", modifiers: [])
                    Button("Photo Commander Circular Loupe") { NotificationCenter.default.post(name: NSNotification.Name("MenuAction"), object: "apertureLoupe") }
                    Button("100% Full-Canvas Zoom") { NotificationCenter.default.post(name: NSNotification.Name("MenuAction"), object: "toggleLoupe") }
                    Button("Show / Hide HUD") { NotificationCenter.default.post(name: NSNotification.Name("MenuAction"), object: "toggleHUD") }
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
            PhotoCommanderSettingsView(store: store)
        }
}
}

struct PhotoCommanderSettingsView: View {
    @State private var selectedSettingsTab = "general"
    @AppStorage("inspectorSide") private var inspectorSide: String = "left"
    @AppStorage("autoAdvanceOnRate") private var autoAdvanceOnRate: Bool = true
    @AppStorage("apTabProjects") private var showProjectsTab: Bool = true
    @AppStorage("apTabMetadata") private var showMetadataTab: Bool = true
    @AppStorage("apTabAdjustments") private var showAdjustmentsTab: Bool = true
    @AppStorage("apTabTether") private var showTetherTab: Bool = true
    @AppStorage("apTabPresets") private var showPresetsTab: Bool = true
    @ObservedObject var store: LibraryStore
    @AppStorage("appearanceMode") private var appearanceMode: Int = 0
    @AppStorage("pcAdjustmentFontSize") private var adjFontSize: Double = 10
    @AppStorage("pcAutoRAWExposure") private var autoRAWExposure: Bool = true
    @AppStorage("pcAutoRAWExposureOffset") private var autoRAWExposureOffset: Double = -0.25
    @State private var cacheCount: Int = 0
    @State private var denoiseCacheMB: Double = 0

    private func invalidateRAWPreviews() {
        EditPreviewCache.clearAll()
        GridThumbCache.clearDisk()
        RenderBridge.shared.invalidateAutoExposureCache()
        store.statusText = "RAW previews will rebuild with the new brightness"
    }

    private func refreshCacheStats() {
        cacheCount = store.cleanUpCache.count
        let dir = FileManager.default.urls(for: .cachesDirectory, in: .userDomainMask).first!
            .appendingPathComponent("PhotoCommanderAIDenoise", isDirectory: true)
        var bytes: Int64 = 0
        if let files = try? FileManager.default.contentsOfDirectory(at: dir, includingPropertiesForKeys: [.fileSizeKey]) {
            for f in files {
                bytes += Int64((try? f.resourceValues(forKeys: [.fileSizeKey]).fileSize) ?? 0)
            }
        }
        denoiseCacheMB = Double(bytes) / 1_048_576.0
    }

    var body: some View {
        TabView(selection: $selectedSettingsTab) {
            Form {
                Section("Library & Workflow") {
                    Toggle("Auto-Save Edits to Apple Photos", isOn: $store.autoSaveEnabled)
                    Text("Automatically saves adjustments in the background when editing or switching photos.")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                    Toggle("Advance to Next Photo After Rating / Rejecting", isOn: $autoAdvanceOnRate)
                }

                Section("RAW Metering") {
                    Toggle("Auto-Expose Unedited RAW Files", isOn: $autoRAWExposure)
                        .onChange(of: autoRAWExposure) { _, _ in invalidateRAWPreviews() }
                    Text("Meters each RAW like ON1 / Apple Photos so bright originals are not washed out and dark originals are lifted. Your Exposure slider still works normally on top.")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                    if autoRAWExposure {
                        Picker("RAW As-Shot Brightness", selection: $autoRAWExposureOffset) {
                            Text("Darker (−0.6 EV)").tag(-0.6)
                            Text("Slightly Darker (−0.25 EV)").tag(-0.25)
                            Text("Default (0 EV)").tag(0.0)
                            Text("Brighter (+0.5 EV)").tag(0.5)
                        }
                        .pickerStyle(.menu)
                        .onChange(of: autoRAWExposureOffset) { _, _ in invalidateRAWPreviews() }
                    }
                    HStack {
                        Button("Rebuild RAW Previews") { invalidateRAWPreviews() }
                        Spacer()
                    }
                }
            }
            .formStyle(.grouped)
            .tabItem { Label("General", systemImage: "gearshape") }
            .tag("general")

            Form {
                Section("Workspace Layout") {
                    Picker("Inspector & Edit Bar Position", selection: $inspectorSide) {
                        Text("Left Side (Classic Studio Layout)").tag("left")
                        Text("Right Side (Capture One / Lightroom)").tag("right")
                    }
                    .pickerStyle(.radioGroup)
                    Text("Controls which side holds the Projects, Info, and Adjustments inspector.")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }

                Section("Aperture Inspector Tabs") {
                    Toggle("Projects", isOn: $showProjectsTab)
                    Toggle("Metadata", isOn: $showMetadataTab)
                    Toggle("Adjustments", isOn: $showAdjustmentsTab)
                    Toggle("Tether", isOn: $showTetherTab)
                    Toggle("Presets", isOn: $showPresetsTab)
                    Text("Show or hide individual tabs in the Edit Mode inspector, just like Apple Aperture.")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
            }
            .formStyle(.grouped)
            .tabItem { Label("Layout", systemImage: "sidebar.left") }
            .tag("layout")

            Form {
                Section("Theme") {
                    Picker("Appearance", selection: $appearanceMode) {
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
                }

                Section("Typography") {
                    Picker("Adjustment Panel Font Size", selection: $adjFontSize) {
                        Text("6 pt").tag(6.0)
                        Text("8 pt").tag(8.0)
                        Text("10 pt").tag(10.0)
                        Text("12 pt").tag(12.0)
                    }
                    .pickerStyle(.segmented)
                    Text("Changes the label size across all adjustment cards and sliders.")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
            }
            .formStyle(.grouped)
            .tabItem { Label("Appearance", systemImage: "paintbrush") }
            .tag("appearance")

            SettingsEditModulesTabView()
                .tabItem { Label("Edit Modules", systemImage: "checklist") }
                .tag("modules")

            VStack(alignment: .leading, spacing: 12) {
                Text("Saved Studio Presets").font(.headline)
                DarktableUserPresetsCard(store: store)
                Spacer()
            }
            .padding(20)
            .tabItem { Label("Presets", systemImage: "sparkles") }
            .tag("presets")

            Form {
                Section("Generative Clean Up (LaMa)") {
                    LabeledContent("Engine") {
                        Text("LaMa (big-lama.pt)").foregroundStyle(.secondary)
                    }
                    LabeledContent("In-Memory Inpaint Cache") {
                        Text("\(cacheCount) item(s)").monospacedDigit()
                    }
                    Button("Clear Clean Up Cache") {
                        store.cleanUpCache.removeAll()
                        refreshCacheStats()
                    }
                    .disabled(cacheCount == 0)
                }

                Section("RAW AI Denoise Cache") {
                    LabeledContent("Disk Cache Size") {
                        Text(String(format: "%.1f MB", denoiseCacheMB)).monospacedDigit()
                    }
                    Button("Clear RAW AI Denoise Cache") {
                        let dir = FileManager.default.urls(for: .cachesDirectory, in: .userDomainMask).first!
                            .appendingPathComponent("PhotoCommanderAIDenoise", isDirectory: true)
                        try? FileManager.default.removeItem(at: dir)
                        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
                        refreshCacheStats()
                        store.statusText = "Cleared RAW AI Denoise disk cache"
                    }
                    .disabled(denoiseCacheMB < 0.1)
                }
            }
            .formStyle(.grouped)
            .tabItem { Label("Editing & AI", systemImage: "wand.and.stars") }
            .tag("ai_editing")

            GcAIModelsTab(store: store)
                .tabItem { Label("AI Models", systemImage: "cpu") }
                .tag("ai_models")
        }
        .frame(minWidth: 640, idealWidth: 660, minHeight: 540, idealHeight: 610)
        .onReceive(NotificationCenter.default.publisher(for: Notification.Name("OpenAIModelsSettings"))) { _ in
            selectedSettingsTab = "ai_models"
        }
        .onAppear {
            refreshCacheStats()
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
enum SidebarModalItem: Identifiable {
    case rename(String)
    case create(Int, String?)
    case delete(DeleteItem)
    var id: String {
        switch self {
        case .rename(let s): return "rename_\(s)"
        case .create(let m, let pid): return "create_\(m)_\(pid ?? "root")"
        case .delete(let d): return "delete_\(d.id)"
        }
    }
}
struct DeleteItem: Identifiable { let id: String; let title: String; let isFolder: Bool }

struct PhotoCommanderSearchField: View {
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
            TextField("Search Horses, Places, People, RAW...", text: $draft)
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
        .background(Button("") { focused = true }.keyboardShortcut("f", modifiers: .command).frame(width: 0, height: 0).opacity(0))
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


struct PhotoCommanderVideoPlayerView: NSViewRepresentable {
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
        ("Navigation & View", [("Grid / Places Map", "G / V (⌘1 / ⌘2)"), ("Toggle Edit Viewer", "E"), ("Full Screen", "F  or  ⌃⌘F"), ("Histogram & EXIF HUD", "H  or  I"), ("Photo Commander Loupe / 100% Zoom", "L (`) / Z"), ("Before-After / Split", "⇧⌘B / \\"), ("Prev / Next Photo", "← / →"), ("Search Library", "⌘F")]),
        ("Brushes & Retouch", [("Spot Heal / Adj Brush", "X / B"), ("Dodge (+) / Burn (−)", "O / ⇧O"), ("AI Mask Overlay", "M"), ("Brush Size − / +", "[ / ]"), ("Auto Enhance / Horizon", "⌘U / ⌥⌘L"), ("AI Subject Mask / Auto-Crop", "⇧⌘M / ⌥⌘C"), ("AI RAW Denoise", "⇧⌘D"), ("Rotate Left / Right", "⌘R / ⌥⌘R")]),
        ("Merge, Stacks & Metadata", [("Panorama / Focus Stack", "⌃⌘P / ⌃⌘S"), ("Stack / Unstack / ML Stack", "⌥⌘G / ⇧⌥⌘G / ⌥⌘K"), ("Collapse / Promote Pick", "⌥' / ⌘\\"), ("Rename Photo(s)", "⌘↩"), ("Live Text OCR", "⇧⌘T"), ("Copy / Paste Adjustments", "⇧⌘C / ⇧⌘V"), ("Rate / Reject / Fav", "1–5, 0 / 9 / .")]),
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

struct GcAIModelsTab: View {
    @ObservedObject var store: LibraryStore
    @ObservedObject private var updater = AIModelUpdater.shared
    @AppStorage("pcUseDeltaModelUpdates") private var useDeltaUpdates: Bool = true
    private struct GcModelSpec: Identifiable {
        let id: String; let section: String; let title: String; let subtitle: String; let size: String; let rec: Bool
    }
    private let specs: [GcModelSpec] = [
        .init(id: "birefnet-lite-2024-fp16-webgpu", section: "MASKS", title: "BiRefNet lite (Zheng et al.)", subtitle: "The Subject and Background masks, on the GPU · MIT", size: "114 MB", rec: true),
        .init(id: "sam2.1-hiera-small-fp32", section: "MASKS", title: "Segment Anything 2.1", subtitle: "The Object mask, from points and boxes · Apache-2.0", size: "184 MB", rec: true),
        .init(id: "sam3-fp16-top16-1", section: "MASKS", title: "SAM 3 (Meta)", subtitle: "The People mask: a person, or a part of one, asked for by name · SAM License", size: "1.0 GB", rec: false),
        .init(id: "eomt-s-coco-panoptic-640", section: "MASKS", title: "EoMT-S (Kerssies et al.)", subtitle: "The Sky mask: where the picture's sky is · MIT", size: "96 MB", rec: true),
        .init(id: "da3-metric-large-1", section: "MASKS", title: "Depth Anything 3 Metric Large (ByteDance Seed)", subtitle: "The Depth mask: how far each part of the picture is · Apache-2.0", size: "2.0 GB", rec: false),
        .init(id: "big-lama-dynamic-fp32", section: "REMOVE", title: "LaMa (Suvorov et al.)", subtitle: "The eraser: what was behind what it removes · Apache-2.0", size: "209 MB", rec: false),
        .init(id: "rorem-mixed-fp16", section: "REMOVE", title: "RORem-mixed (Li et al.)", subtitle: "The generative remove: what was behind what it removes, on the GPU · CreativeML Open RAIL++-M", size: "5.5 GB", rec: false),
        .init(id: "rorem-mixed-fast-fp16", section: "REMOVE", title: "RORem-mixed (Fast)", subtitle: "The generative remove in four steps: quicker, rougher on large areas · CreativeML Open RAIL++-M", size: "400 MB", rec: true),
        .init(id: "greycard-denoise-fast-v19", section: "DENOISE", title: "AI Denoise · Light", subtitle: "Fast neural RAW & RGB noise reduction", size: "5 MB", rec: true),
        .init(id: "greycard-denoise-balanced-v15", section: "DENOISE", title: "AI Denoise · Natural", subtitle: "Balanced detail-preserving neural denoiser", size: "9 MB", rec: true),
        .init(id: "greycard-denoise-best-v20", section: "DENOISE", title: "AI Denoise · Studio AI", subtitle: "Maximum quality neural RAW & RGB denoiser", size: "20 MB", rec: false)
    ]
    private var modelsFolder: URL {
        FileManager.default.urls(for: .cachesDirectory, in: .userDomainMask).first!
            .appendingPathComponent("greycard/models", isDirectory: true)
    }
    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 18) {
                VStack(alignment: .leading, spacing: 8) {
                    Text("DOWNLOADS").font(.caption.weight(.semibold)).foregroundColor(.secondary)
                    VStack(alignment: .leading, spacing: 8) {
                        HStack {
                            Text("Folder").font(.subheadline)
                            Button {
                                try? FileManager.default.createDirectory(at: modelsFolder, withIntermediateDirectories: true)
                                NSWorkspace.shared.open(modelsFolder)
                            } label: { Label("Choose...", systemImage: "folder") }
                            .buttonStyle(.bordered).controlSize(.small)
                            Spacer()
                        }
                        Text(modelsFolder.path).font(.caption).foregroundColor(.secondary).textSelection(.enabled)
                        HStack(spacing: 8) {
                            Button {
                                for m in specs where m.rec && !(store.gcModelStatus[m.id] ?? false) {
                                    store.downloadGcModel(m.id, label: m.title)
                                }
                            } label: { Label("Download all", systemImage: "square.and.arrow.down") }
                            .buttonStyle(.bordered).controlSize(.small)

                            Button {
                                updater.checkAllModels(ids: specs.map { $0.id }, installedMap: store.gcModelStatus)
                            } label: {
                                if updater.isCheckingAll {
                                    HStack(spacing: 4) { ProgressView().controlSize(.mini); Text("Checking...") }
                                } else {
                                    Label("Check for Updates", systemImage: "arrow.triangle.2.circlepath")
                                }
                            }
                            .buttonStyle(.bordered).controlSize(.small)
                            .disabled(updater.isCheckingAll)

                            if !updater.outdatedModelIDs.isEmpty {
                                Button {
                                    for uid in updater.outdatedModelIDs {
                                        let title = specs.first(where: { $0.id == uid })?.title ?? uid
                                        updater.states[uid] = .checking
                                        store.downloadGcModel(uid, label: title, isUpdate: true)
                                    }
                                } label: { Label("Update All (\(updater.outdatedModelIDs.count))", systemImage: "arrow.down.circle.fill") }
                                .buttonStyle(.borderedProminent).controlSize(.small)
                            }
                        }
                        Toggle("Use binary delta patches (bspatch) when available (downloads only changed bytes)", isOn: $useDeltaUpdates)
                            .toggleStyle(.checkbox)
                            .font(.caption)
                        Text(updater.lastCheckedText).font(.caption2).foregroundColor(.secondary)
                        if let note = updater.newDenoiseReleaseNote {
                            Text(note).font(.caption.weight(.medium)).foregroundColor(.orange)
                        }
                    }
                    .padding(12)
                    .background(Color.primary.opacity(0.05), in: RoundedRectangle(cornerRadius: 8))
                }
                ForEach(["MASKS", "REMOVE", "DENOISE"], id: \.self) { sec in
                    VStack(alignment: .leading, spacing: 6) {
                        Text(sec).font(.caption.weight(.semibold)).foregroundColor(.secondary)
                        VStack(spacing: 0) {
                            let group = specs.filter { $0.section == sec }
                            ForEach(Array(group.enumerated()), id: \.element.id) { idx, m in
                                HStack(alignment: .top, spacing: 12) {
                                    VStack(alignment: .leading, spacing: 3) {
                                        Text(m.title).font(.subheadline.weight(.semibold))
                                        Text(m.subtitle).font(.caption).foregroundColor(.secondary)
                                    }
                                    Spacer()
                                    VStack(alignment: .trailing, spacing: 4) {
                                        Text(m.size).font(.caption).foregroundColor(.secondary)
                                        if store.gcDownloadingModels.contains(m.id) {
                                            let prog = updater.progressByID[m.id]
                                            VStack(alignment: .trailing, spacing: 3) {
                                                HStack(spacing: 5) {
                                                    ProgressView(value: prog?.fraction ?? 0.0, total: 1.0)
                                                        .progressViewStyle(.linear)
                                                        .frame(width: 90)
                                                        .tint(.orange)
                                                    Text("\(Int(((prog?.fraction ?? 0.0) * 100).rounded()))%")
                                                        .font(.caption2.bold().monospacedDigit())
                                                        .foregroundColor(.orange)
                                                }
                                                Text(prog?.formattedCountdown ?? "Starting download...")
                                                    .font(.system(size: 10).monospacedDigit())
                                                    .foregroundColor(.secondary)
                                            }
                                        } else if store.gcModelStatus[m.id] ?? false {
                                            switch updater.states[m.id] ?? .unknown {
                                            case .checking:
                                                HStack(spacing: 4) { ProgressView().controlSize(.mini); Text("checking...").font(.caption2).foregroundColor(.secondary) }
                                            case .updateAvailable(let reason):
                                                VStack(alignment: .trailing, spacing: 2) {
                                                    Button("Update") {
                                                        updater.states[m.id] = .checking
                                                        store.downloadGcModel(m.id, label: m.title, isUpdate: true)
                                                    }
                                                    .buttonStyle(.borderedProminent).tint(.orange).controlSize(.mini)
                                                    Text(reason).font(.caption2).foregroundColor(.orange)
                                                }
                                            case .upToDate:
                                                Text("up to date ✓").font(.caption).foregroundColor(.green)
                                            case .error(let err):
                                                Text("installed (\(err))").font(.caption2).foregroundColor(.secondary)
                                            default:
                                                Text("in the store").font(.caption).foregroundColor(.green)
                                            }
                                        } else {
                                            Button("Download") { store.downloadGcModel(m.id, label: m.title) }
                                                .buttonStyle(.bordered).controlSize(.mini)
                                        }
                                    }
                                }
                                .padding(.horizontal, 12).padding(.vertical, 9)
                                if idx < group.count - 1 { Divider().padding(.leading, 12) }
                            }
                        }
                        .background(Color.primary.opacity(0.05), in: RoundedRectangle(cornerRadius: 8))
                    }
                }
            }
            .padding(16)
        }
        .onAppear { store.refreshGcModelsStatus() }
    }
}


private let trashThumbQueue: OperationQueue = {
    let q = OperationQueue()
    q.maxConcurrentOperationCount = 4
    q.qualityOfService = .userInitiated
    return q
}()

struct AsyncTrashThumbView: View {
    let url: URL
    let size: CGFloat
    @State private var thumb: NSImage? = nil
    @State private var didFinish: Bool = false

    var body: some View {
        ZStack {
            RoundedRectangle(cornerRadius: 6).fill(Color.white.opacity(0.06))
            if let thumb {
                Image(nsImage: thumb)
                    .resizable()
                    .scaledToFill()
                    .frame(width: size, height: size)
                    .clipped()
                    .cornerRadius(6)
            } else if url.path.hasPrefix("/icloud-trashed/") {
                VStack(spacing: 6) {
                    Image(systemName: "icloud.fill")
                        .font(.title2)
                        .foregroundColor(.orange)
                    Text("iCloud")
                        .font(.caption2.bold())
                        .foregroundColor(.secondary)
                }
            } else if didFinish {
                Image(systemName: "photo")
                    .font(.title2)
                    .foregroundColor(.secondary)
            } else {
                ProgressView().controlSize(.small)
            }
        }
        .frame(width: size, height: size)
        .onAppear {
            if url.path.hasPrefix("/icloud-trashed/") {
                didFinish = true
                return
            }
            guard !didFinish && thumb == nil else { return }
            let targetURL = url
            trashThumbQueue.addOperation {
                var result: NSImage? = nil
                let ext = targetURL.pathExtension.lowercased()
                if ["mov", "mp4", "m4v", "avi"].contains(ext) {
                    let asset = AVURLAsset(url: targetURL)
                    let gen = AVAssetImageGenerator(asset: asset)
                    gen.appliesPreferredTrackTransform = true
                    gen.maximumSize = CGSize(width: 360, height: 360)
                    if let cg = try? gen.copyCGImage(at: .zero, actualTime: nil) {
                        result = NSImage(cgImage: cg, size: NSSize(width: cg.width, height: cg.height))
                    }
                } else {
                    let opts: [CFString: Any] = [
                        kCGImageSourceCreateThumbnailFromImageAlways: true,
                        kCGImageSourceShouldCacheImmediately: true,
                        kCGImageSourceCreateThumbnailWithTransform: true,
                        kCGImageSourceThumbnailMaxPixelSize: 360
                    ]
                    if let imgSrc = CGImageSourceCreateWithURL(targetURL as CFURL, nil),
                       let cg = CGImageSourceCreateThumbnailAtIndex(imgSrc, 0, opts as CFDictionary) {
                        result = NSImage(cgImage: cg, size: NSSize(width: cg.width, height: cg.height))
                    } else if let direct = NSImage(contentsOf: targetURL) {
                        result = direct
                    }
                }
                if result == nil {
                    result = NSWorkspace.shared.icon(forFile: targetURL.path)
                }
                DispatchQueue.main.async {
                    self.thumb = result
                    self.didFinish = true
                }
            }
        }
    }
}
