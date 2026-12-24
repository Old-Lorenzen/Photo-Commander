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
        w.title = "Photo Commander Hjælp"
        w.isReleasedWhenClosed = false
        w.contentView = view
        w.center()
        w.makeKeyAndOrderFront(nil)
        self.window = w
    }
}

enum HelpData {
    static let topics: [HelpTopic] = [
        HelpTopic(id: "workspace", category: "1. Kom godt i gang", title: "Brugerflade & arbejdsområde", icon: "macwindow", summary: "Overblik over lærred, værktøjslinje og den 3-fanede Inspector.", sections: [
            HelpSection(heading: "Hovedværktøjslinjen", body: "Hurtig adgang til Import, Eksport, Ny, Opret (Lysbord, Diasshow, Bog & PDF, Web Journal) samt Løft/Stempel.", shortcut: nil, tips: ["Skift mellem Browser og Steder i samlingsbjælken."]),
            HelpSection(heading: "3-fanet Inspector", body: "Bibliotek, Info og Justeringer med Aperture Amber-markering. Kan placeres i venstre eller højre side under Indstillinger.", shortcut: "⌘,", tips: ["Info viser EXIF, ansigter/kæledyr og kort."])
        ]),
        HelpTopic(id: "import_dam", category: "2. Import og organisering", title: "Import, Album & Smart Albums", icon: "photo.on.rectangle.angled", summary: "Importer RAW/JPEG og organiser med mapper og dynamiske filtre.", sections: [
            HelpSection(heading: "Importer billeder og mapper", body: "Understøtter enkeltfiler, mapper og RAW+JPEG-parring. Skjulte systemfiler springes over.", shortcut: "⇧⌘I", tips: ["Træk filer eller mapper direkte ind i vinduet."]),
            HelpSection(heading: "Smart Albums & Vaults", body: "Filtrer på nøgleord, kamera, objektiv eller billeder ikke i album. Klik Show Vaults nederst i Bibliotek for backup.", shortcut: nil, tips: ["Smart Albums opdateres automatisk."])
        ])
    ]
}

enum HelpData2 {
    static let topics: [HelpTopic] = [
        HelpTopic(id: "search_places", category: "2. Import og organisering", title: "Smart Søgning & Steder", icon: "magnifyingglass", summary: "Find billeder via personer, kæledyr, EXIF eller kort.", sections: [
            HelpSection(heading: "Smart Søgning & Kort", body: "Søg på Personer, Kæledyr, Favoritter, Minder, Nøgleord og kamera/objektiv. Skift til Steder for GPS-kort med klynger.", shortcut: "⌘F", tips: ["Zoom ind på en klynge for enkeltbilleder."])
        ]),
        HelpTopic(id: "scene_referred", category: "3. Billedredigering", title: "Scene-Referred Farvepipeline", icon: "slider.horizontal.3", summary: "Lineær GPU-farvebehandling med CAT16 og AgX.", sections: [
            HelpSection(heading: "Tone, Hvidbalance & AgX", body: "CAT16 hvidbalance, lineær eksponering, Log2 EV Tone Equalizer og AgX højlysrulning omkring 18.45% mid-gray.", shortcut: nil, tips: ["Skiftes under Lys -> Indstillinger."]),
            HelpSection(heading: "Løft & Stempel", body: "Kopier justeringer fra ét billede og indsæt på andre markerede billeder.", shortcut: "⇧⌘C / ⇧⌘V", tips: ["Nulstil alle ændringer i Justeringer-fanen."])
        ]),
        HelpTopic(id: "ai_tools", category: "4. AI-værktøjer", title: "AI RAW Denoise & Super Resolution", icon: "sparkles", summary: "Lokal AI-støjreduktion og 2x opskalering på Apple Silicon.", sections: [
            HelpSection(heading: "AI RAW Denoise & 2x", body: "NAFNet-SIDD og SCUNet fjerner støj lokalt via MPS. Brug Super Resolution 2x i Justeringer til dobbelt opløsning.", shortcut: "⇧⌘D", tips: ["Kører 100% lokalt på din Mac."])
        ]),
        HelpTopic(id: "projects", category: "5. Præsentation & Eksport", title: "Lysbord, Diasshow & Genveje", icon: "keyboard", summary: "Præsentation, eksport og hurtige tastaturgenveje.", sections: [
            HelpSection(heading: "Opret & Eksport", body: "Brug Opret-menuen til Lysbord, Diasshow, Bog & PDF eller Web Journal. Eksporter redigerede filer eller uændrede originaler.", shortcut: "⇧⌘E", tips: ["⌘? åbner dette hjælpevindue."])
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
                TextField("Søg i hjælpen...", text: $searchText).textFieldStyle(.roundedBorder).padding(10)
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
