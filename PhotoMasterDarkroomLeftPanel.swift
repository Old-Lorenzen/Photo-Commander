import SwiftUI
import AppKit

/// Darktable-inspired left darkroom panel: Navigator, History Stack, Snapshots.
/// Shown next to the canvas while editing; the module controls live in the right panel.
struct DarkroomLeftPanel: View {
    @ObservedObject var store: LibraryStore
    @ObservedObject var dt = DarktableEmbeddedEngine.shared
    @Binding var showLoupe: Bool
    @Binding var showBefore: Bool
    @Binding var splitCompare: Bool
    @Binding var showFilmstrip: Bool
    @Binding var showPanel: Bool

    @State private var snapshots: [NSImage?] = [nil, nil, nil]
    @State private var inspectingSnapshot: Int? = nil
    @AppStorage("pcLeftNavExpanded") private var expandNavigator: Bool = true
    @AppStorage("pcLeftHistoryExpanded") private var expandHistory: Bool = true
    @AppStorage("pcLeftSnapshotsExpanded") private var expandSnapshots: Bool = true

    @AppStorage("apTabProjects") private var showProjectsTab: Bool = true
    @AppStorage("apTabMetadata") private var showMetadataTab: Bool = true
    @AppStorage("apTabAdjustments") private var showAdjustmentsTab: Bool = true
    @AppStorage("apTabTether") private var showTetherTab: Bool = true
    @AppStorage("apTabPresets") private var showPresetsTab: Bool = true
    @State private var selectedApertureTab: String = "adjustments"
    @State private var expandedProjectFolders: Set<String> = Set(UserDefaults.standard.stringArray(forKey: "lastExpandedFolderIDs") ?? [])

    private var visibleApertureTabs: [(id: String, label: String, icon: String)] {
        var list: [(String, String, String)] = []
        if showProjectsTab { list.append(("projects", "Projects", "folder")) }
        if showMetadataTab { list.append(("metadata", "Metadata", "info.circle")) }
        if showAdjustmentsTab { list.append(("adjustments", "Adjustments", "slider.horizontal.3")) }
        if showTetherTab { list.append(("tether", "Tether", "camera.metering.spot")) }
        if showPresetsTab { list.append(("presets", "Presets", "sparkles")) }
        if list.isEmpty { list.append(("adjustments", "Adjustments", "slider.horizontal.3")) }
        return list
    }

    private var activeTabID: String {
        visibleApertureTabs.contains(where: { $0.id == selectedApertureTab }) ? selectedApertureTab : (visibleApertureTabs.first?.id ?? "adjustments")
    }

    private var navImage: NSImage? { store.navigatorImage ?? store.previewImage ?? store.originalImage }
    private var activeModules: [String] { dt.enabledModules.sorted() }
    private var visibleProjectNodes: [SidebarNode] {
        var out: [SidebarNode] = []
        func walk(_ nodes: [SidebarNode], depth: Int) {
            for var n in nodes {
                n.depth = depth
                out.append(n)
                if (n.isFolder || !(n.children?.isEmpty ?? true)) && expandedProjectFolders.contains(n.id),
                   let kids = n.children {
                    walk(kids, depth: depth + 1)
                }
            }
        }
        walk(store.albumTree, depth: 0)
        return out
    }

    var body: some View {
        VStack(spacing: 0) {
            HStack(spacing: 4) {
                HStack(spacing: 2) {
                    ForEach(visibleApertureTabs, id: \.id) { tab in
                        let active = (activeTabID == tab.id)
                        Button {
                            withAnimation(.easeOut(duration: 0.14)) { selectedApertureTab = tab.id }
                        } label: {
                            VStack(spacing: 2) {
                                Image(systemName: tab.icon)
                                    .font(.system(size: 10.5, weight: .semibold))
                                Text(tab.label)
                                    .font(.system(size: 9.5, weight: active ? .semibold : .regular))
                                    .lineLimit(1)
                                    .minimumScaleFactor(0.75)
                            }
                            .foregroundColor(active ? .orange : .white.opacity(0.68))
                            .frame(maxWidth: .infinity)
                            .padding(.vertical, 4)
                            .background(active ? Color.white.opacity(0.14) : Color.clear, in: RoundedRectangle(cornerRadius: 5, style: .continuous))
                            .contentShape(Rectangle())
                        }
                        .buttonStyle(.plain)
                        .help(tab.label)
                    }
                }
                .padding(2)
                .background(Color.black.opacity(0.35), in: RoundedRectangle(cornerRadius: 7, style: .continuous))

                Button { withAnimation { showPanel = false } } label: {
                    Image(systemName: "chevron.left.square").font(.system(size: 12)).foregroundColor(.secondary)
                }.buttonStyle(.plain).help("Hide Inspector Panel")
            }
            .padding(.horizontal, 8).padding(.vertical, 7)
            Divider().opacity(0.3)

            switch activeTabID {
            case "projects":
                ScrollView(.vertical, showsIndicators: false) {
                    VStack(alignment: .leading, spacing: 4) {
                        ForEach(visibleProjectNodes) { node in
                            Button {
                                if node.isFolder || !(node.children?.isEmpty ?? true) {
                                    if expandedProjectFolders.contains(node.id) {
                                        expandedProjectFolders.remove(node.id)
                                    } else {
                                        expandedProjectFolders.insert(node.id)
                                    }
                                    UserDefaults.standard.set(Array(expandedProjectFolders), forKey: "lastExpandedFolderIDs")
                                }
                                store.selectedAlbumID = node.id
                                store.loadAssets()
                            } label: {
                                HStack(spacing: 6) {
                                    if node.isFolder || !(node.children?.isEmpty ?? true) {
                                        Image(systemName: expandedProjectFolders.contains(node.id) ? "chevron.down" : "chevron.right")
                                            .font(.system(size: 9, weight: .bold))
                                            .foregroundColor(.secondary)
                                            .frame(width: 10)
                                    } else {
                                        Spacer().frame(width: 10)
                                    }
                                    Image(systemName: node.isFolder ? "folder.fill" : node.icon)
                                        .font(.system(size: 11))
                                        .foregroundColor(node.isFolder ? Color(red: 0.24, green: 0.62, blue: 0.98) : .orange)
                                    Text(node.title).font(.system(size: 12)).lineLimit(1)
                                    Spacer()
                                }
                                .padding(.horizontal, 8).padding(.vertical, 5)
                                .padding(.leading, CGFloat(node.depth * 12))
                                .background(store.selectedAlbumID == node.id ? Color.white.opacity(0.14) : Color.clear, in: RoundedRectangle(cornerRadius: 6))
                            }.buttonStyle(.plain)
                        }
                    }
                    .padding(10)
                }
            case "metadata":
                MetadataInspectorView(store: store) {}
            case "tether":
                TetheredCaptureInspectorView(store: store)
            case "presets":
                ScrollView(.vertical, showsIndicators: false) {
                    DarktableUserPresetsCard(store: store)
                        .padding(10)
                }
            default:
                ScrollView(.vertical, showsIndicators: false) {
                    VStack(alignment: .leading, spacing: 12) {
                        navigatorCard
                        historyCard
                        snapshotsCard
                    }
                    .padding(10)
                }
            }
        }
        .background(Color(red: 0.125, green: 0.135, blue: 0.155))
    }

    // MARK: - Navigator

    private var navigatorCard: some View {
        VStack(alignment: .leading, spacing: 7) {
            collapsibleHeader("Navigator", icon: "square.grid.3x3", isExpanded: $expandNavigator)
            if expandNavigator {
            ZStack {
                RoundedRectangle(cornerRadius: 8, style: .continuous).fill(Color.black.opacity(0.45))
                if let img = navImage {
                    Image(nsImage: img).resizable().scaledToFit()
                        .frame(maxWidth: .infinity).frame(height: 128)
                        .clipped().cornerRadius(8)
                } else {
                    Image(systemName: "photo").font(.system(size: 26)).foregroundColor(.secondary)
                }
            }
            .frame(height: 128)
            HStack(spacing: 4) {
                navButton("Fit", icon: "arrow.up.left.and.arrow.down.right", active: !showLoupe) {
                    showLoupe = false
                }
                navButton("1:1", icon: "plus.magnifyingglass", active: showLoupe) {
                    showLoupe = true
                }
                navButton("Before", icon: "rectangle.on.rectangle", active: showBefore) {
                    showBefore.toggle(); if showBefore { splitCompare = false }
                }
                navButton("Filmstrip", icon: "film.stack", active: showFilmstrip) { showFilmstrip.toggle() }
            }
            if let img = navImage {
                Text("\(Int(img.size.width)) × \(Int(img.size.height)) px")
                    .font(.system(size: 9.5, design: .monospaced)).foregroundColor(.secondary)
            }
            }
        }
        .darkroomCard()
    }

    // MARK: - History Stack

    private var historyCard: some View {
        VStack(alignment: .leading, spacing: 7) {
            HStack(spacing: 6) {
                collapsibleHeader("History Stack", icon: "clock.arrow.circlepath", isExpanded: $expandHistory, badge: activeModules.isEmpty ? nil : "\(activeModules.count)")
                if expandHistory {
                    Button("Reset") { dt.resetAll(store); dt.historyEntries.removeAll() }
                        .font(.system(size: 9.5)).buttonStyle(.plain).foregroundColor(.orange)
                }
            }
            if expandHistory {
            Text("History end · RAW C-pixelpipe")
                .font(.system(size: 9)).foregroundColor(.secondary)
                .padding(.horizontal, 7).padding(.vertical, 4)
                .frame(maxWidth: .infinity, alignment: .leading)
                .background(Color.orange.opacity(0.14), in: RoundedRectangle(cornerRadius: 5))

            ForEach(activeModules, id: \.self) { mod in
                HStack(spacing: 6) {
                    Button {
                        dt.enabledModules.remove(mod)
                        dt.syncAndRender(store, interactive: false)
                    } label: {
                        Image(systemName: "power.circle.fill").font(.system(size: 11)).foregroundColor(.orange)
                    }.buttonStyle(.plain).help("Disable \(mod)")
                    Text(mod).font(.system(size: 10.5, design: .monospaced)).lineLimit(1)
                    Spacer()
                    if let spec = dtModuleSpec(mod) {
                        Text("v\(spec.version)").font(.system(size: 8.5)).foregroundColor(.secondary)
                    }
                }
                .padding(.horizontal, 6).padding(.vertical, 4)
                .background(Color.white.opacity(0.04), in: RoundedRectangle(cornerRadius: 5))
            }

            if !dt.historyEntries.isEmpty {
                Divider().opacity(0.25)
                ForEach(Array(dt.historyEntries.suffix(8).enumerated()), id: \.offset) { _, entry in
                    Text(entry).font(.system(size: 9)).foregroundColor(.secondary).lineLimit(1)
                }
                Button("Compress History") { dt.historyEntries.removeAll() }
                    .font(.system(size: 9.5)).buttonStyle(.plain).foregroundColor(.secondary)
            }
            }
        }
        .darkroomCard()
    }

    // MARK: - Snapshots

    private var snapshotsCard: some View {
        VStack(alignment: .leading, spacing: 7) {
            collapsibleHeader("Snapshots", icon: "camera.aperture", isExpanded: $expandSnapshots)
            if expandSnapshots {
            HStack(spacing: 6) {
                ForEach(0..<3, id: \.self) { i in
                    Button {
                        if snapshots[safe: i] == nil {
                            snapshots[i] = navImage?.copy() as? NSImage
                        } else {
                            inspectingSnapshot = inspectingSnapshot == i ? nil : i
                        }
                    } label: {
                        ZStack {
                            RoundedRectangle(cornerRadius: 6, style: .continuous)
                                .fill(Color.white.opacity(0.05))
                                .frame(height: 50)
                            if let snap = snapshots[safe: i], let s = snap {
                                Image(nsImage: s).resizable().scaledToFill().frame(height: 50).clipped().cornerRadius(6)
                            } else {
                                VStack(spacing: 2) {
                                    Image(systemName: "plus").font(.system(size: 11))
                                    Text("\(i + 1)").font(.system(size: 8.5))
                                }.foregroundColor(.secondary)
                            }
                        }
                        .overlay(
                            RoundedRectangle(cornerRadius: 6, style: .continuous)
                                .stroke(inspectingSnapshot == i ? Color.orange : Color.white.opacity(0.12), lineWidth: inspectingSnapshot == i ? 1.5 : 0.7)
                        )
                    }.buttonStyle(.plain)
                }
            }
            if let idx = inspectingSnapshot, let snap = snapshots[safe: idx], let img = snap {
                Image(nsImage: img).resizable().scaledToFit().frame(height: 120).cornerRadius(6)
                Button("Close Snapshot") { inspectingSnapshot = nil }.font(.system(size: 9.5)).buttonStyle(.plain).foregroundColor(.orange)
            }
            Text("Click a slot to capture the current look; click again to compare.")
                .font(.system(size: 9)).foregroundColor(.secondary).fixedSize(horizontal: false, vertical: true)
            }
        }
        .darkroomCard()
    }

    private func dtModuleSpec(_ id: String) -> DTIOPModuleSpec? {
        DarktableSchemaStore.shared.spec(for: id)
    }

    private func sectionTitle(_ title: String, icon: String) -> some View {
        HStack(spacing: 5) {
            Image(systemName: icon).font(.system(size: 10)).foregroundColor(.orange)
            Text(title).font(.system(size: 10.5, weight: .semibold))
            Spacer()
        }
    }

    private func collapsibleHeader(_ title: String, icon: String, isExpanded: Binding<Bool>, badge: String? = nil) -> some View {
        Button {
            withAnimation(.easeInOut(duration: 0.15)) {
                isExpanded.wrappedValue.toggle()
            }
        } label: {
            HStack(spacing: 5) {
                Image(systemName: isExpanded.wrappedValue ? "chevron.down" : "chevron.right")
                    .font(.system(size: 8.5, weight: .bold))
                    .foregroundColor(.secondary)
                    .frame(width: 10)
                Image(systemName: icon).font(.system(size: 10)).foregroundColor(.orange)
                Text(title).font(.system(size: 10.5, weight: .semibold)).foregroundColor(.primary)
                if let badge {
                    Text(badge)
                        .font(.system(size: 8.5, weight: .bold).monospacedDigit())
                        .foregroundColor(.orange)
                        .padding(.horizontal, 5).padding(.vertical, 1)
                        .background(Color.orange.opacity(0.16), in: Capsule())
                }
                Spacer(minLength: 4)
            }
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
    }

    private func navButton(_ title: String, icon: String, active: Bool, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            VStack(spacing: 2) {
                Image(systemName: icon).font(.system(size: 11))
                Text(title).font(.system(size: 8.5))
            }
            .frame(maxWidth: .infinity).padding(.vertical, 5)
            .background(active ? Color.orange.opacity(0.22) : Color.white.opacity(0.04), in: RoundedRectangle(cornerRadius: 6))
            .foregroundColor(active ? .orange : .secondary)
        }.buttonStyle(.plain)
    }
}

private extension View {
    func darkroomCard() -> some View {
        self.padding(9)
            .background(Color.white.opacity(0.045), in: RoundedRectangle(cornerRadius: 9, style: .continuous))
            .overlay(RoundedRectangle(cornerRadius: 9, style: .continuous).stroke(Color.white.opacity(0.08), lineWidth: 0.7))
    }
}
