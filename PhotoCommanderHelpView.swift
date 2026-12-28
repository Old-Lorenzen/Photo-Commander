import SwiftUI
import AppKit

struct HelpSection: Identifiable, Hashable {
    let id = UUID()
    let heading: String
    let body: String
    let shortcut: String?
    let tips: [String]
}

struct HelpTopic: Identifiable, Hashable {
    let id: String
    let category: String
    let title: String
    let icon: String
    let summary: String
    let sections: [HelpSection]
}

final class HelpWindowController {
    static let shared = HelpWindowController()
    private var window: NSWindow?

    func show() {
        if let w = window { w.makeKeyAndOrderFront(nil); return }
        let view = NSHostingView(rootView: PhotoCommanderHelpView())
        let w = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 820, height: 560), styleMask: [.titled, .closable, .resizable, .miniaturizable], backing: .buffered, defer: false)
        w.title = "Photo Commander Help"
        w.isReleasedWhenClosed = false
        w.contentView = view
        w.center()
        w.makeKeyAndOrderFront(nil)
        self.window = w
    }
}

enum HelpData {
    static let topics: [HelpTopic] = [
        HelpTopic(id: "workspace", category: "1. Getting Started", title: "Interface & Workspace", icon: "macwindow", summary: "Overview of the canvas, toolbar, and 3-tab Inspector.", sections: [
            HelpSection(heading: "Main Toolbar", body: "Quick access to Import, Export, New, Create (Light Table, Slideshow, Book & PDF, Web Journal), and Lift/Stamp.", shortcut: nil, tips: ["Switch between Browser and Places in the collections bar."]),
            HelpSection(heading: "3-Tab Inspector", body: "Library, Info, and Adjustments with Photo Commander Amber highlights. Can be positioned on the left or right in Settings.", shortcut: "⌘,", tips: ["Info shows EXIF metadata, faces/pets, and map."])
        ]),
        HelpTopic(id: "import_dam", category: "2. Import & Organization", title: "Import, Album & Smart Albums", icon: "photo.on.rectangle.angled", summary: "Import RAW/JPEG and organize with folders and dynamic filters.", sections: [
            HelpSection(heading: "Import Photos & Folders", body: "Supports single files, folders, and RAW+JPEG pairs. Hidden system files are skipped.", shortcut: "⇧⌘I", tips: ["Drag files or folders directly into the window."]),
            HelpSection(heading: "Smart Albums & Vaults", body: "Filter by keywords, camera, lens, or photos not in an album. Click Show Vaults at the bottom of Library for backups.", shortcut: nil, tips: ["Smart Albums update automatically."])
        ])
    ]
}

enum HelpData2 {
    static let topics: [HelpTopic] = [
        HelpTopic(id: "search_places", category: "2. Import & Organization", title: "Smart Search & Places", icon: "magnifyingglass", summary: "Find photos by people, pets, EXIF data, or map.", sections: [
            HelpSection(heading: "Smart Search & Map", body: "Search by People, Pets, Favorites, Memories, Keywords, and camera/lens. Switch to Places for a clustered GPS map.", shortcut: "⌘F", tips: ["Zoom in on a cluster to view individual photos."])
        ]),
        HelpTopic(id: "scene_referred", category: "3. Photo Editing", title: "Scene-Referred Color Pipeline", icon: "slider.horizontal.3", summary: "Linear GPU color processing with CAT16 and AgX.", sections: [
            HelpSection(heading: "Tone, White Balance & AgX", body: "CAT16 white balance, linear exposure, Log2 EV Tone Equalizer, and AgX highlight roll-off around 18.45% mid-gray.", shortcut: nil, tips: ["Toggle under Light -> Options."]),
            HelpSection(heading: "Lift & Stamp", body: "Copy adjustments from one photo and paste onto other selected photos.", shortcut: "⇧⌘C / ⇧⌘V", tips: ["Reset all changes in the Adjustments tab."])
        ]),
        HelpTopic(id: "ai_tools", category: "4. AI Tools", title: "AI RAW Denoise & Super Resolution", icon: "sparkles", summary: "Local AI noise reduction and 2x upscaling on Apple Silicon.", sections: [
            HelpSection(heading: "AI RAW Denoise & 2x", body: "Natural (NAFNet) and Deep AI (SCUNet) remove noise locally via MPS. Use Super Resolution 2x in Adjustments for double resolution.", shortcut: "⇧⌘D", tips: ["Runs 100% locally on your Mac."])
        ]),
        HelpTopic(id: "projects", category: "5. Presentation & Export", title: "Light Table, Slideshow & Shortcuts", icon: "keyboard", summary: "Presentation, export, and quick keyboard shortcuts.", sections: [
            HelpSection(heading: "Create & Export", body: "Use the Create menu for Light Table, Slideshow, Book & PDF, or Web Journal. Export edited files or unmodified originals.", shortcut: "⇧⌘E", tips: ["⌘? opens this help window."])
        ])
    ]
}

struct PhotoCommanderHelpView: View {
    @State private var searchText = ""
    @State private var selectedID = "workspace"
    private var allTopics: [HelpTopic] { HelpData.topics + HelpData2.topics }
    private var filtered: [HelpTopic] {
        let q = searchText.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        if q.isEmpty { return allTopics }
        return allTopics.filter { $0.title.lowercased().contains(q) || $0.summary.lowercased().contains(q) || $0.sections.contains { $0.heading.lowercased().contains(q) || $0.body.lowercased().contains(q) } }
    }
    private var active: HelpTopic { filtered.first(where: { $0.id == selectedID }) ?? filtered.first ?? allTopics[0] }
    var body: some View {
        NavigationSplitView {
            VStack(spacing: 0) {
                TextField("Search help...", text: $searchText).textFieldStyle(.roundedBorder).padding(10)
                List(filtered, selection: $selectedID) { t in
                    Label(t.title, systemImage: t.icon).tag(t.id)
                }.listStyle(.sidebar)
            }.navigationSplitViewColumnWidth(min: 220, ideal: 240)
        } detail: { HelpDetailPane(topic: active) }
        .preferredColorScheme(.dark)
    }
}

struct HelpDetailPane: View {
    let topic: HelpTopic
    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 18) {
                HStack(spacing: 12) {
                    Image(systemName: topic.icon).font(.title).foregroundStyle(Color(red: 0.96, green: 0.65, blue: 0.14))
                    VStack(alignment: .leading) {
                        Text(topic.category).font(.caption).foregroundStyle(.secondary)
                        Text(topic.title).font(.title2.bold())
                    }
                }
                Text(topic.summary).foregroundStyle(.secondary)
                ForEach(topic.sections) { sec in
                    VStack(alignment: .leading, spacing: 8) {
                        HStack {
                            Text(sec.heading).font(.headline)
                            Spacer()
                            if let sc = sec.shortcut { Text(sc).font(.caption.monospaced()).padding(.horizontal, 6).padding(.vertical, 2).background(Color.white.opacity(0.1)).cornerRadius(4) }
                        }
                        Text(sec.body)
                        ForEach(sec.tips, id: \.self) { tip in Label(tip, systemImage: "lightbulb.fill").font(.callout).foregroundStyle(.secondary) }
                    }.padding(12).background(Color.white.opacity(0.05)).cornerRadius(8)
                }
            }.padding(22)
        }
    }
}

final class ShortcutsWindowController {
    static let shared = ShortcutsWindowController()
    private var window: NSWindow?

    func show() {
        if let w = window { w.makeKeyAndOrderFront(nil); return }
        let view = NSHostingView(rootView: KeyboardShortcutsCheatSheetView())
        let w = NSWindow(
            contentRect: NSRect(x: 0, y: 0, width: 760, height: 600),
            styleMask: [.titled, .closable, .resizable, .miniaturizable],
            backing: .buffered,
            defer: false
        )
        w.title = "Photo Commander — Keyboard Shortcuts"
        w.isReleasedWhenClosed = false
        w.contentView = view
        w.center()
        w.makeKeyAndOrderFront(nil)
        self.window = w
    }
}

struct ShortcutEntry: Identifiable {
    let id = UUID()
    let category: String
    let action: String
    let keys: String
}

struct KeyboardShortcutsCheatSheetView: View {
    @State private var query: String = ""

    private let allShortcuts: [ShortcutEntry] = [
        ShortcutEntry(category: "Navigation & Workspace", action: "Open Edit View / Return to Grid", keys: "Return / Esc"),
        ShortcutEntry(category: "Navigation & Workspace", action: "Toggle Edit View", keys: "E"),
        ShortcutEntry(category: "Navigation & Workspace", action: "Previous / Next Photo", keys: "← / →"),
        ShortcutEntry(category: "Navigation & Workspace", action: "Toggle Filmstrip", keys: "F"),
        ShortcutEntry(category: "Navigation & Workspace", action: "Toggle Loupe Magnifier", keys: "Z"),
        ShortcutEntry(category: "Navigation & Workspace", action: "Toggle Inspector Sidebar", keys: "⌘I"),
        ShortcutEntry(category: "Navigation & Workspace", action: "Adjustments Inspector", keys: "⌘1"),
        ShortcutEntry(category: "Navigation & Workspace", action: "Info & Visual Look Up Inspector", keys: "⌘2"),
        ShortcutEntry(category: "Navigation & Workspace", action: "Open Settings", keys: "⌘,"),
        ShortcutEntry(category: "Navigation & Workspace", action: "Open Keyboard Shortcuts", keys: "⌘/"),
        ShortcutEntry(category: "Selection & Culling", action: "Select All / Deselect All", keys: "⌘A / ⇧⌘A"),
        ShortcutEntry(category: "Selection & Culling", action: "Multi-Select / Range Select", keys: "⌘+Click / ⇧+Click"),
        ShortcutEntry(category: "Selection & Culling", action: "Star Rating (0–5 Stars)", keys: "0 – 5"),
        ShortcutEntry(category: "Selection & Culling", action: "Flag Pick / Reject / Unflagged", keys: "P / X / U"),
        ShortcutEntry(category: "Selection & Culling", action: "Toggle Favorite", keys: "."),
        ShortcutEntry(category: "Selection & Culling", action: "Add to Quick Collection", keys: "B"),
        ShortcutEntry(category: "Selection & Culling", action: "Move Selected to Trash", keys: "⌘⌫"),
        ShortcutEntry(category: "Editing & Adjustments", action: "Compare Before / After", keys: "\\"),
        ShortcutEntry(category: "Editing & Adjustments", action: "Auto Enhance", keys: "⌘U"),
        ShortcutEntry(category: "Editing & Adjustments", action: "Auto-Straighten Horizon", keys: "⌥⌘L"),
        ShortcutEntry(category: "Editing & Adjustments", action: "Crop & Straighten Overlay", keys: "C"),
        ShortcutEntry(category: "Editing & Adjustments", action: "Rotate Left / Right 90°", keys: "⌘[ / ⌘]"),
        ShortcutEntry(category: "Editing & Adjustments", action: "Copy / Paste Adjustments", keys: "⇧⌘C / ⇧⌘V"),
        ShortcutEntry(category: "Editing & Adjustments", action: "Undo / Redo Edit", keys: "⌘Z / ⇧⌘Z"),
        ShortcutEntry(category: "Brushes & Retouch", action: "Dodge / Burn Brush", keys: "O / ⇧O"),
        ShortcutEntry(category: "Brushes & Retouch", action: "Generative Remove Brush", keys: "Q"),
        ShortcutEntry(category: "Brushes & Retouch", action: "Decrease / Increase Brush Size", keys: "[ / ]"),
        ShortcutEntry(category: "File, Import & Export", action: "Import Photos or Folders", keys: "⇧⌘I"),
        ShortcutEntry(category: "File, Import & Export", action: "Export Selected Photos", keys: "⇧⌘E"),
        ShortcutEntry(category: "File, Import & Export", action: "Save Adjustments to Apple Photos", keys: "⌘S"),
        ShortcutEntry(category: "File, Import & Export", action: "Start Slideshow", keys: "⌥⌘S")
    ]

    private var filtered: [ShortcutEntry] {
        let q = query.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        guard !q.isEmpty else { return allShortcuts }
        return allShortcuts.filter {
            $0.action.lowercased().contains(q) || $0.keys.lowercased().contains(q) || $0.category.lowercased().contains(q)
        }
    }

    private var categories: [String] {
        var seen: [String] = []
        for item in filtered where !seen.contains(item.category) { seen.append(item.category) }
        return seen
    }

    var body: some View {
        VStack(spacing: 0) {
            HStack(spacing: 10) {
                Image(systemName: "keyboard").font(.title2).foregroundColor(.orange)
                VStack(alignment: .leading, spacing: 2) {
                    Text("Keyboard Shortcuts").font(.headline)
                    Text("\(filtered.count) shortcuts available").font(.caption).foregroundColor(.secondary)
                }
                Spacer()
                TextField("Filter shortcuts...", text: $query)
                    .textFieldStyle(.roundedBorder)
                    .frame(width: 220)
            }
            .padding(16)
            Divider()
            ScrollView {
                VStack(alignment: .leading, spacing: 16) {
                    ForEach(categories, id: \.self) { cat in
                        VStack(alignment: .leading, spacing: 6) {
                            Text(cat.uppercased()).font(.caption.weight(.bold)).foregroundColor(.orange)
                            VStack(spacing: 0) {
                                let items = filtered.filter { $0.category == cat }
                                ForEach(Array(items.enumerated()), id: \.element.id) { idx, item in
                                    HStack {
                                        Text(item.action).font(.system(size: 13))
                                        Spacer()
                                        Text(item.keys)
                                            .font(.system(size: 12, weight: .semibold, design: .monospaced))
                                            .padding(.horizontal, 8).padding(.vertical, 3)
                                            .background(Color.primary.opacity(0.08), in: RoundedRectangle(cornerRadius: 5))
                                    }
                                    .padding(.horizontal, 12).padding(.vertical, 7)
                                    if idx < items.count - 1 { Divider().padding(.leading, 12) }
                                }
                            }
                            .background(Color(NSColor.controlBackgroundColor).opacity(0.65), in: RoundedRectangle(cornerRadius: 10))
                        }
                    }
                }
                .padding(16)
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
        }
        .frame(width: 760, height: 600)
    }
}
