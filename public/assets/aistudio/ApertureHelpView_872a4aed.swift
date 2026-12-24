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
        let view = NSHostingView(rootView: ApertureHelpView())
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

struct ApertureHelpView: View {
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
