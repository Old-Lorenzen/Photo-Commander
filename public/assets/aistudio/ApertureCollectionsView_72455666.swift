import SwiftUI
import Photos

struct AssetUUIDThumbView: View {
    let uuid: String?
    let fallbackIcon: String
    @State private var img: NSImage?
    var body: some View {
        ZStack {
            Color(white: 0.16)
            if let img { Image(nsImage: img).resizable().scaledToFill() }
            else { Image(systemName: fallbackIcon).font(.system(size: 28, weight: .light)).foregroundColor(.white.opacity(0.35)) }
        }
        .onAppear { loadThumb() }
        .onChange(of: uuid) { _, _ in loadThumb() }
    }
    private func loadThumb() {
        guard let u = uuid, !u.isEmpty else { return }
        let key = ("UUID_" + u) as NSString
        if let cached = GridThumbCache.shared.object(forKey: key) { self.img = cached; return }
        guard let asset = PHAsset.fetchAssets(withLocalIdentifiers: ["\(u)/L0/001"], options: nil).firstObject else { return }
        let opts = PHImageRequestOptions(); opts.deliveryMode = .opportunistic; opts.resizeMode = .fast; opts.isNetworkAccessAllowed = true
        PHImageManager.default().requestImage(for: asset, targetSize: CGSize(width: 520, height: 520), contentMode: .aspectFill, options: opts) { im, _ in
            if let im { GridThumbCache.shared.setObject(im, forKey: key); self.img = im }
        }
    }
}

struct CollectionNodeCoverView: View {
    let node: SidebarNode
    @State private var imgs: [NSImage] = []

    var body: some View {
        ZStack {
            Color(white: 0.16)
            if imgs.count >= 4 {
                VStack(spacing: 2) {
                    HStack(spacing: 2) {
                        Image(nsImage: imgs[0]).resizable().scaledToFill().frame(width: 73, height: 73).clipped()
                        Image(nsImage: imgs[1]).resizable().scaledToFill().frame(width: 73, height: 73).clipped()
                    }
                    HStack(spacing: 2) {
                        Image(nsImage: imgs[2]).resizable().scaledToFill().frame(width: 73, height: 73).clipped()
                        Image(nsImage: imgs[3]).resizable().scaledToFill().frame(width: 73, height: 73).clipped()
                    }
                }
            } else if let first = imgs.first {
                Image(nsImage: first).resizable().scaledToFill().frame(width: 148, height: 148).clipped()
            } else {
                Image(systemName: node.isFolder ? "folder.fill" : "photo.on.rectangle")
                    .font(.system(size: 30, weight: .light))
                    .foregroundColor(.white.opacity(0.35))
            }
            if node.isFolder {
                VStack {
                    HStack {
                        Spacer()
                        Image(systemName: "folder.fill")
                            .font(.system(size: 11, weight: .semibold))
                            .foregroundColor(.white)
                            .padding(6)
                            .background(Color.black.opacity(0.5), in: Circle())
                    }
                    Spacer()
                }.padding(8)
            }
        }
        .onAppear { loadCovers() }
    }

    private func collectAlbumIDs(_ n: SidebarNode) -> [String] {
        if !n.isFolder { return [n.id] }
        return (n.children ?? []).flatMap { collectAlbumIDs($0) }
    }

    private func loadCovers() {
        let ids = collectAlbumIDs(node).prefix(4)
        let opts = PHImageRequestOptions()
        opts.deliveryMode = .opportunistic
        opts.resizeMode = .fast
        opts.isNetworkAccessAllowed = true
        for aid in ids {
            guard let col = PHAssetCollection.fetchAssetCollections(withLocalIdentifiers: [aid], options: nil).firstObject else { continue }
            let fetchOpts = PHFetchOptions()
            fetchOpts.sortDescriptors = [NSSortDescriptor(key: "creationDate", ascending: false)]
            fetchOpts.fetchLimit = 1
            let key = ("COVER_" + aid) as NSString
            if let hit = GridThumbCache.shared.object(forKey: key) {
                if !self.imgs.contains(where: { $0 === hit }) && self.imgs.count < 4 { self.imgs.append(hit) }; continue
            }
            guard let asset = PHAsset.fetchAssets(in: col, options: fetchOpts).firstObject else { continue }
            PHImageManager.default().requestImage(for: asset, targetSize: CGSize(width: 240, height: 240), contentMode: .aspectFill, options: opts) { im, _ in
                if let im {
                    GridThumbCache.shared.setObject(im, forKey: key)
                    if !self.imgs.contains(where: { $0 === im }) && self.imgs.count < 4 { self.imgs.append(im) }
                }
            }
        }
    }
}

struct CollectionsOverviewView: View {
    @ObservedObject var store: LibraryStore
    @ObservedObject var smartSearch: SmartSearchManager
    var onSelectCollection: (String) -> Void
    var onOpenMap: () -> Void
    var onOpenPeople: () -> Void
    private let pinnedItems: [(id: String, title: String, icon: String, locked: Bool)] = [
        ("OTHER_FAV", "Favoritter", "heart.fill", false),
        ("OTHER_RECENT_SAVED", "Gemt for nylig", "square.and.arrow.down.fill", false),
        ("OTHER_MAP", "Kort", "map.fill", false),
        ("MEDIA_VIDEO", "Videoer", "video.fill", false),
        ("MEDIA_SCREEN", "Skærmbilleder", "camera.viewfinder", false),
        ("PEOPLE_ALL", "Personer og kæledyr", "person.2.fill", false),
        ("RECENTLY_DELETED", "Slettet for nylig", "trash.fill", true)
    ]
    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 26) {
                Text("Samlinger").font(.system(size: 26, weight: .bold)).padding(.top, 8)
                if !smartSearch.memories.isEmpty {
                    VStack(alignment: .leading, spacing: 12) {
                        Button(action: { onSelectCollection("MEMORIES_ALL") }) { HStack(spacing: 4) { Text("Minder").font(.system(size: 16, weight: .bold)); Image(systemName: "chevron.right").font(.system(size: 12, weight: .bold)).foregroundColor(.secondary) } }.buttonStyle(.plain)
                        ScrollView(.horizontal, showsIndicators: false) {
                            HStack(spacing: 14) {
                                ForEach(smartSearch.memories, id: \.id) { mem in
                                    Button(action: { onSelectCollection(mem.id) }) {
                                        ZStack(alignment: .bottomLeading) {
                                            AssetUUIDThumbView(uuid: mem.keyUUID, fallbackIcon: "sparkles.rectangle.stack").frame(width: 245, height: 230).clipped()
                                            LinearGradient(colors: [.clear, .black.opacity(0.25), .black.opacity(0.85)], startPoint: .top, endPoint: .bottom)
                                            HStack(alignment: .bottom) {
                                                VStack(alignment: .leading, spacing: 2) {
                                                    Text(mem.title).font(.system(size: 15, weight: .bold)).foregroundColor(.white).lineLimit(2)
                                                    Text(mem.subtitle.isEmpty ? "\(mem.count) billeder" : mem.subtitle.uppercased()).font(.system(size: 10, weight: .semibold)).foregroundColor(.white.opacity(0.75)).lineLimit(1)
                                                }
                                                Spacer()
                                                Image(systemName: "play.fill").font(.system(size: 11)).foregroundColor(.white).padding(8).background(Color.white.opacity(0.22), in: Circle())
                                            }.padding(14)
                                        }.frame(width: 245, height: 230).cornerRadius(14).overlay(RoundedRectangle(cornerRadius: 14).stroke(Color.white.opacity(0.12), lineWidth: 1))
                                    }.buttonStyle(.plain)
                                }
                            }
                        }
                    }
                }
                VStack(alignment: .leading, spacing: 12) {
                    HStack(spacing: 4) { Text("Fastgjort").font(.system(size: 16, weight: .bold)); Image(systemName: "chevron.right").font(.system(size: 12, weight: .bold)).foregroundColor(.secondary) }
                    ScrollView(.horizontal, showsIndicators: false) {
                        HStack(spacing: 12) {
                            ForEach(pinnedItems, id: \.id) { item in
                                let sampleUUID = item.locked ? nil : smartSearch.sampleUUIDForCollection(item.id)
                                Button(action: {
                                    if item.id == "OTHER_MAP" { onOpenMap() }
                                    else if item.id == "PEOPLE_ALL" { onOpenPeople() }
                                    else { onSelectCollection(item.id) }
                                }) {
                                    ZStack(alignment: .bottomLeading) {
                                        AssetUUIDThumbView(uuid: sampleUUID, fallbackIcon: item.icon).frame(width: 148, height: 148).clipped()
                                        LinearGradient(colors: [.clear, .black.opacity(0.78)], startPoint: .center, endPoint: .bottom)
                                        VStack {
                                            HStack { Spacer(); Image(systemName: item.locked ? "lock.fill" : item.icon).font(.system(size: 11, weight: .semibold)).foregroundColor(.white).padding(6).background(Color.black.opacity(0.45), in: Circle()) }
                                            Spacer()
                                            HStack { Text(item.title).font(.system(size: 12, weight: .semibold)).foregroundColor(.white).lineLimit(1); Spacer() }
                                        }.padding(10)
                                    }.frame(width: 148, height: 148).cornerRadius(12).overlay(RoundedRectangle(cornerRadius: 12).stroke(Color.white.opacity(0.12), lineWidth: 1))
                                }.buttonStyle(.plain)
                            }
                        }
                    }
                }
                if !store.albumTree.isEmpty {
                    VStack(alignment: .leading, spacing: 12) {
                        Button(action: { onSelectCollection("ALL_ALBUMS") }) { HStack(spacing: 4) { Text("Album").font(.system(size: 16, weight: .bold)); Image(systemName: "chevron.right").font(.system(size: 12, weight: .bold)).foregroundColor(.secondary) } }.buttonStyle(.plain)
                        ScrollView(.horizontal, showsIndicators: false) {
                            HStack(spacing: 12) {
                                ForEach(store.albumTree.prefix(20)) { node in
                                    Button(action: { onSelectCollection(node.id) }) {
                                        VStack(alignment: .leading, spacing: 6) {
                                            CollectionNodeCoverView(node: node).frame(width: 148, height: 148).cornerRadius(12).overlay(RoundedRectangle(cornerRadius: 12).stroke(Color.white.opacity(0.12), lineWidth: 1))
                                            Text(node.title).font(.system(size: 12, weight: .medium)).foregroundColor(.primary).lineLimit(1).frame(width: 148, alignment: .leading)
                                        }
                                    }.buttonStyle(.plain)
                                }
                            }
                        }
                    }
                }
            }.padding(.horizontal, 22).padding(.bottom, 28)
        }.background(Color(white: 0.11))
    }
}
struct FocusedPortraitThumbView: View {
    let uuid: String?
    let faceX: Double
    let faceY: Double
    let faceSize: Double
    @State private var img: NSImage?

    var body: some View {
        GeometryReader { geo in
            ZStack {
                Color(white: 0.18)
                if let img {
                    let s = max(1.35, min(3.4, 0.58 / max(0.14, faceSize)))
                    let dx = (0.5 - faceX) * geo.size.width * s
                    let dy = (faceY - 0.5) * geo.size.height * s
                    Image(nsImage: img)
                        .resizable()
                        .scaledToFill()
                        .frame(width: geo.size.width, height: geo.size.height)
                        .scaleEffect(s)
                        .offset(x: dx, y: dy)
                } else {
                    Image(systemName: "person.crop.circle.fill")
                        .font(.system(size: 38, weight: .light))
                        .foregroundColor(.white.opacity(0.35))
                }
            }
        }
        .onAppear { loadThumb() }
        .onChange(of: uuid) { _, _ in loadThumb() }
    }

    private func loadThumb() {
        guard let u = uuid, !u.isEmpty else { return }
        let key = ("FACE_" + u) as NSString
        if let cached = GridThumbCache.shared.object(forKey: key) { self.img = cached; return }
        guard let asset = PHAsset.fetchAssets(withLocalIdentifiers: ["\(u)/L0/001"], options: nil).firstObject else { return }
        let opts = PHImageRequestOptions(); opts.deliveryMode = .opportunistic; opts.resizeMode = .fast; opts.isNetworkAccessAllowed = true
        PHImageManager.default().requestImage(for: asset, targetSize: CGSize(width: 480, height: 480), contentMode: .aspectFill, options: opts) { im, _ in
            if let im { GridThumbCache.shared.setObject(im, forKey: key); self.img = im }
        }
    }
}

struct PeopleOverviewView: View {
    @ObservedObject var smartSearch: SmartSearchManager
    var onSelectPerson: (String) -> Void
    @State private var renamingPerson: SmartIndexPayload.PersonItem? = nil
    @State private var renameText: String = ""
    @State private var sortByName: Bool = false

    private var sortedPeople: [SmartIndexPayload.PersonItem] {
        smartSearch.topPeople.sorted { x, y in
            let fx = smartSearch.favoritePersonIDs.contains(x.id)
            let fy = smartSearch.favoritePersonIDs.contains(y.id)
            if fx != fy { return fx && !fy }
            if sortByName { return x.name.localizedCaseInsensitiveCompare(y.name) == .orderedAscending }
            return x.count > y.count
        }
    }

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 26) {
                if !smartSearch.topGroups.isEmpty {
                    VStack(alignment: .leading, spacing: 12) {
                        Text("Grupper").font(.system(size: 16, weight: .bold))
                        ScrollView(.horizontal, showsIndicators: false) {
                            HStack(spacing: 14) {
                                ForEach(smartSearch.topGroups) { grp in
                                    ZStack(alignment: .bottomLeading) {
                                        AssetUUIDThumbView(uuid: grp.keyUUID, fallbackIcon: "person.2.fill")
                                            .frame(width: 310, height: 225)
                                            .clipped()
                                        LinearGradient(colors: [.clear, .clear, .black.opacity(0.8)], startPoint: .top, endPoint: .bottom)
                                        VStack(alignment: .leading, spacing: 2) {
                                            Text(grp.name).font(.system(size: 13.5, weight: .semibold)).foregroundColor(.white)
                                            Text("\(grp.count) billeder").font(.system(size: 10.5)).foregroundColor(.white.opacity(0.75))
                                        }.padding(14)
                                    }
                                    .frame(width: 310, height: 225)
                                    .cornerRadius(14)
                                    .overlay(RoundedRectangle(cornerRadius: 14).stroke(Color.white.opacity(0.14), lineWidth: 1))
                                    .contentShape(Rectangle())
                                    .onTapGesture { onSelectPerson(grp.id) }
                                }
                            }
                        }
                    }
                }

                VStack(alignment: .leading, spacing: 14) {
                    HStack {
                        Text("Personer og kæledyr").font(.system(size: 16, weight: .bold))
                        Spacer()
                        Menu {
                            Button("Antal billeder") { sortByName = false }
                            Button("Navn (A–Å)") { sortByName = true }
                        } label: {
                            Text("Sorter").font(.system(size: 13, weight: .medium)).foregroundColor(.accentColor)
                        }.menuStyle(.borderlessButton)
                    }

                    LazyVGrid(columns: [GridItem(.adaptive(minimum: 175, maximum: 220), spacing: 14)], spacing: 14) {
                        ForEach(sortedPeople) { person in
                            let sampleUUID = person.keyUUID ?? smartSearch.sampleUUIDForQuery(person.query)
                            let isFav = smartSearch.favoritePersonIDs.contains(person.id)
                            ZStack(alignment: .topTrailing) {
                                ZStack(alignment: .bottomLeading) {
                                    FocusedPortraitThumbView(
                                        uuid: sampleUUID,
                                        faceX: person.faceX ?? 0.5,
                                        faceY: person.faceY ?? 0.5,
                                        faceSize: person.faceSize ?? 0.35
                                    )
                                    .frame(height: 245)
                                    .allowsHitTesting(false)

                                    LinearGradient(colors: [.clear, .clear, .black.opacity(0.84)], startPoint: .top, endPoint: .bottom)
                                        .allowsHitTesting(false)

                                    VStack(alignment: .leading, spacing: 2) {
                                        Text(person.name).font(.system(size: 13.5, weight: .semibold)).foregroundColor(.white).lineLimit(1)
                                        Text("\(person.count)").font(.system(size: 10.5)).foregroundColor(.white.opacity(0.75))
                                    }
                                    .padding(12)
                                    .allowsHitTesting(false)
                                }
                                .frame(height: 245)
                                .cornerRadius(14)
                                .overlay(RoundedRectangle(cornerRadius: 14).stroke(Color.white.opacity(0.14), lineWidth: 1))
                                .contentShape(Rectangle())
                                .onTapGesture { onSelectPerson(person.id) }

                                Button(action: { smartSearch.toggleFavoritePerson(person.id) }) {
                                    Image(systemName: isFav ? "heart.fill" : "heart")
                                        .font(.system(size: 12, weight: .semibold))
                                        .foregroundColor(isFav ? .red : .white.opacity(0.9))
                                        .padding(7)
                                        .background(Color.black.opacity(0.45), in: Circle())
                                }
                                .buttonStyle(.plain)
                                .padding(8)
                            }
                            .contextMenu {
                                Button("Åbn billeder med \(person.name)") { onSelectPerson(person.id) }
                                Button("Omdøb...") { renamingPerson = person; renameText = person.name }
                                Button(isFav ? "Fjern fra favoritter" : "Gør til favorit") { smartSearch.toggleFavoritePerson(person.id) }
                            }
                        }
                    }
                }
            }.padding(22)
        }
        .background(Color(white: 0.11))
        .alert("Omdøb person eller kæledyr", isPresented: Binding(get: { renamingPerson != nil }, set: { if !$0 { renamingPerson = nil } })) {
            TextField("Navn", text: $renameText)
            Button("Gem") {
                if let p = renamingPerson { smartSearch.renamePerson(id: p.id, newName: renameText) }
                renamingPerson = nil
            }
            Button("Annuller", role: .cancel) { renamingPerson = nil }
        }
    }
}

struct AllAlbumsGridView: View {
    @ObservedObject var store: LibraryStore
    var onSelectCollection: (String) -> Void

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 18) {
                HStack {
                    Text("Alle album").font(.system(size: 24, weight: .bold))
                    Spacer()
                    Text("\(store.albumTree.count) mapper og album").font(.caption).foregroundColor(.secondary)
                }.padding(.top, 8)

                LazyVGrid(columns: [GridItem(.adaptive(minimum: 155, maximum: 190), spacing: 16)], spacing: 20) {
                    ForEach(store.albumTree) { node in
                        Button(action: { onSelectCollection(node.id) }) {
                            VStack(alignment: .leading, spacing: 6) {
                                CollectionNodeCoverView(node: node)
                                    .frame(width: 156, height: 156)
                                    .cornerRadius(12)
                                    .overlay(RoundedRectangle(cornerRadius: 12).stroke(Color.white.opacity(0.14), lineWidth: 1))
                                Text(node.title)
                                    .font(.system(size: 12.5, weight: .semibold))
                                    .foregroundColor(.primary)
                                    .lineLimit(1)
                                    .frame(width: 156, alignment: .leading)
                                if let kids = node.children, !kids.isEmpty {
                                    Text("\(kids.count) album").font(.system(size: 11)).foregroundColor(.secondary)
                                }
                            }
                        }.buttonStyle(.plain)
                    }
                }
            }.padding(22)
        }.background(Color(white: 0.11))
    }
}

struct PersonDetailHeaderBar: View {
    @ObservedObject var smartSearch: SmartSearchManager
    let personID: String
    var onBack: () -> Void
    @State private var showRename = false
    @State private var nameInput = ""

    var body: some View {
        let item = smartSearch.topPeople.first(where: { $0.id == personID || $0.query == personID }) ?? smartSearch.topGroups.first(where: { $0.id == personID })
        if let person = item {
            ZStack(alignment: .bottomLeading) {
                AssetUUIDThumbView(uuid: person.keyUUID, fallbackIcon: "person.2.fill")
                    .frame(maxWidth: .infinity, minHeight: 175, maxHeight: 175)
                    .clipped()
                    .allowsHitTesting(false)
                LinearGradient(colors: [.black.opacity(0.45), .black.opacity(0.2), .black.opacity(0.92)], startPoint: .top, endPoint: .bottom)
                    .allowsHitTesting(false)
                VStack(alignment: .leading) {
                    Button(action: onBack) {
                        HStack(spacing: 4) {
                            Image(systemName: "chevron.left")
                            Text("Personer og kæledyr")
                        }
                        .font(.system(size: 12, weight: .semibold))
                        .foregroundColor(.white)
                        .padding(.horizontal, 10).padding(.vertical, 5)
                        .background(Color.black.opacity(0.45), in: Capsule())
                    }.buttonStyle(.plain)
                    Spacer()
                    HStack(alignment: .bottom) {
                        VStack(alignment: .leading, spacing: 2) {
                            Text(person.name).font(.system(size: 26, weight: .bold)).foregroundColor(.white)
                            Text("\(person.count) billeder").font(.system(size: 12, weight: .medium)).foregroundColor(.white.opacity(0.8))
                        }
                        Spacer()
                        Button(action: { nameInput = person.name; showRename = true }) {
                            Label("Omdøb", systemImage: "pencil")
                                .font(.system(size: 12, weight: .semibold))
                                .padding(.horizontal, 12).padding(.vertical, 6)
                                .background(Color.white.opacity(0.22), in: Capsule())
                                .foregroundColor(.white)
                        }.buttonStyle(.plain)
                    }
                }.padding(16)
            }
            .frame(height: 175)
            .clipped()
            .alert("Omdøb person eller kæledyr", isPresented: $showRename) {
                TextField("Navn", text: $nameInput)
                Button("Gem") { smartSearch.renamePerson(id: person.id, newName: nameInput) }
                Button("Annuller", role: .cancel) {}
            }
        }
    }
}

struct MemoriesOverviewView: View {
    @ObservedObject var smartSearch: SmartSearchManager
    var onSelectMemory: (String) -> Void

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 18) {
                HStack {
                    Text("Minder").font(.system(size: 24, weight: .bold))
                    Spacer()
                    Text("\(smartSearch.memories.count) minder").font(.caption).foregroundColor(.secondary)
                }.padding(.top, 8)

                LazyVGrid(columns: [GridItem(.adaptive(minimum: 250, maximum: 320), spacing: 16)], spacing: 18) {
                    ForEach(smartSearch.memories, id: \.id) { mem in
                        ZStack(alignment: .bottomLeading) {
                            AssetUUIDThumbView(uuid: mem.keyUUID, fallbackIcon: "sparkles.rectangle.stack")
                                .frame(height: 220)
                                .clipped()
                                .allowsHitTesting(false)
                            LinearGradient(colors: [.clear, .black.opacity(0.25), .black.opacity(0.88)], startPoint: .top, endPoint: .bottom)
                                .allowsHitTesting(false)
                            HStack(alignment: .bottom) {
                                VStack(alignment: .leading, spacing: 3) {
                                    Text(mem.title).font(.system(size: 16, weight: .bold)).foregroundColor(.white).lineLimit(2)
                                    Text(mem.subtitle.isEmpty ? "\(mem.count) billeder" : mem.subtitle.uppercased()).font(.system(size: 10, weight: .semibold)).foregroundColor(.white.opacity(0.78)).lineLimit(1)
                                }
                                Spacer()
                                Image(systemName: "play.fill").font(.system(size: 11)).foregroundColor(.white).padding(9).background(Color.white.opacity(0.24), in: Circle())
                            }.padding(14).allowsHitTesting(false)
                        }
                        .frame(height: 220)
                        .cornerRadius(14)
                        .overlay(RoundedRectangle(cornerRadius: 14).stroke(Color.white.opacity(0.14), lineWidth: 1))
                        .contentShape(Rectangle())
                        .onTapGesture { onSelectMemory(mem.id) }
                    }
                }
            }.padding(22)
        }.background(Color(white: 0.11))
    }
}

struct MemoryDetailHeaderBar: View {
    @ObservedObject var smartSearch: SmartSearchManager
    let memoryID: String
    var onBack: () -> Void
    var onPlaySlideshow: () -> Void

    var body: some View {
        if let mem = smartSearch.memories.first(where: { $0.id == memoryID }) {
            ZStack(alignment: .bottomLeading) {
                AssetUUIDThumbView(uuid: mem.keyUUID, fallbackIcon: "sparkles.rectangle.stack")
                    .frame(height: 155)
                    .clipped()
                    .allowsHitTesting(false)
                LinearGradient(colors: [.black.opacity(0.45), .black.opacity(0.25), .black.opacity(0.90)], startPoint: .top, endPoint: .bottom)
                    .allowsHitTesting(false)
                VStack(alignment: .leading) {
                    Button(action: onBack) {
                        HStack(spacing: 4) {
                            Image(systemName: "chevron.left")
                            Text("Minder")
                        }
                        .font(.system(size: 12, weight: .semibold))
                        .foregroundColor(.white)
                        .padding(.horizontal, 9).padding(.vertical, 4)
                        .background(Color.black.opacity(0.45), in: Capsule())
                    }.buttonStyle(.plain)
                    Spacer()
                    HStack(alignment: .bottom) {
                        VStack(alignment: .leading, spacing: 3) {
                            Text(mem.title).font(.system(size: 22, weight: .bold)).foregroundColor(.white)
                            Text(mem.subtitle.isEmpty ? "\(mem.count) billeder" : "\(mem.subtitle.uppercased()) • \(mem.count) billeder").font(.system(size: 11, weight: .semibold)).foregroundColor(.white.opacity(0.8))
                        }
                        Spacer()
                        Button(action: onPlaySlideshow) {
                            Label("Afspil minde", systemImage: "play.fill")
                                .font(.system(size: 12, weight: .semibold))
                                .padding(.horizontal, 12).padding(.vertical, 6)
                                .background(Color.white, in: Capsule())
                                .foregroundColor(.black)
                        }.buttonStyle(.plain)
                    }
                }.padding(16)
            }
            .frame(height: 155)
            .clipped()
        }
    }
}

struct MemorySlideshowPlayerView: View {
    let memoryID: String
    let title: String
    let subtitle: String
    var onClose: () -> Void
    var onShowGrid: () -> Void
    @State private var assets: [PHAsset] = []
    @State private var index: Int = 0
    @State private var isPlaying: Bool = true
    @State private var currentImg: NSImage?
    @State private var kenBurnsScale: CGFloat = 1.0
    @State private var kenBurnsOffset: CGSize = .zero
    @State private var showControls: Bool = true
    private let timer = Timer.publish(every: 3.5, on: .main, in: .common).autoconnect()

    var body: some View {
        ZStack {
            Color.black.ignoresSafeArea()
            if let img = currentImg {
                Image(nsImage: img)
                    .resizable()
                    .scaledToFill()
                    .blur(radius: 55)
                    .opacity(0.45)
                    .ignoresSafeArea()

                Image(nsImage: img)
                    .resizable()
                    .scaledToFit()
                    .scaleEffect(kenBurnsScale)
                    .offset(kenBurnsOffset)
                    .cornerRadius(10)
                    .shadow(color: .black.opacity(0.65), radius: 24, y: 8)
                    .padding(.horizontal, 28)
                    .padding(.vertical, 52)
                    .transition(.opacity)
                    .id(index)
            } else {
                ProgressView().tint(.white)
            }

            LinearGradient(colors: [.black.opacity(0.5), .clear, .clear, .black.opacity(0.85)], startPoint: .top, endPoint: .bottom)
                .allowsHitTesting(false)

            VStack {
                if !assets.isEmpty {
                    HStack(spacing: 3) {
                        ForEach(0..<min(assets.count, 40), id: \.self) { i in
                            Capsule()
                                .fill(i <= index ? Color.white : Color.white.opacity(0.28))
                                .frame(height: 2.5)
                        }
                    }
                    .padding(.horizontal, 20)
                    .padding(.top, 12)
                    .opacity(showControls ? 1 : 0.45)
                }

                HStack {
                    Button(action: onClose) {
                        HStack(spacing: 5) {
                            Image(systemName: "chevron.left")
                            Text("Samlinger")
                        }
                        .font(.system(size: 12, weight: .semibold))
                        .foregroundColor(.white)
                        .padding(.horizontal, 12).padding(.vertical, 6)
                        .background(.ultraThinMaterial, in: Capsule())
                    }.buttonStyle(.plain)
                    Spacer()
                    Button(action: onShowGrid) {
                        Label("Se alle", systemImage: "square.grid.2x2")
                            .font(.system(size: 12, weight: .semibold))
                            .foregroundColor(.white)
                            .padding(.horizontal, 12).padding(.vertical, 6)
                            .background(.ultraThinMaterial, in: Capsule())
                    }.buttonStyle(.plain)
                }
                .padding(.horizontal, 20).padding(.top, 6)
                .opacity(showControls ? 1 : 0)

                Spacer()

                VStack(spacing: 14) {
                    VStack(spacing: 4) {
                        Text(title)
                            .font(.system(size: 32, weight: .bold))
                            .foregroundColor(.white)
                            .shadow(color: .black.opacity(0.75), radius: 10, y: 2)
                        if !subtitle.isEmpty {
                            Text(subtitle.uppercased())
                                .font(.system(size: 11, weight: .semibold))
                                .tracking(1.4)
                                .foregroundColor(.white.opacity(0.85))
                        }
                    }

                    if showControls {
                        HStack(spacing: 18) {
                            Button(action: { step(-1) }) {
                                Image(systemName: "backward.fill").foregroundColor(.white).padding(10).background(.ultraThinMaterial, in: Circle())
                            }.buttonStyle(.plain)
                            Button(action: { isPlaying.toggle() }) {
                                Image(systemName: isPlaying ? "pause.fill" : "play.fill").foregroundColor(.black).padding(13).background(Color.white, in: Circle())
                            }.buttonStyle(.plain)
                            Button(action: { step(1) }) {
                                Image(systemName: "forward.fill").foregroundColor(.white).padding(10).background(.ultraThinMaterial, in: Circle())
                            }.buttonStyle(.plain)
                        }
                        .padding(.horizontal, 16).padding(.vertical, 7)
                        .background(.ultraThinMaterial, in: Capsule())
                    }
                }
                .padding(.bottom, 22)
            }
        }
        .onHover { inside in withAnimation(.easeInOut(duration: 0.25)) { showControls = inside } }
        .onTapGesture { withAnimation(.easeInOut(duration: 0.25)) { showControls.toggle() } }
        .onAppear {
            assets = SmartSearchManager.shared.assetsForSpecialCollection(memoryID)
            index = 0
            loadCurrent()
            animateKenBurns()
        }
        .onReceive(timer) { _ in
            guard isPlaying, assets.count > 1 else { return }
            step(1)
        }
    }

    private func step(_ delta: Int) {
        guard !assets.isEmpty else { return }
        withAnimation(.easeInOut(duration: 0.65)) { index = (index + delta + assets.count) % assets.count }
        loadCurrent()
        animateKenBurns()
    }

    private func animateKenBurns() {
        let mode = index % 4
        kenBurnsScale = (mode == 1) ? 1.07 : 1.0
        kenBurnsOffset = (mode == 2) ? CGSize(width: -12, height: 0) : (mode == 3 ? CGSize(width: 12, height: 0) : .zero)
        withAnimation(.linear(duration: 3.6)) {
            kenBurnsScale = (mode == 1) ? 1.0 : 1.07
            kenBurnsOffset = (mode == 2) ? CGSize(width: 12, height: 0) : (mode == 3 ? CGSize(width: -12, height: 0) : .zero)
        }
    }

    private func loadCurrent() {
        guard assets.indices.contains(index) else { return }
        let opts = PHImageRequestOptions(); opts.deliveryMode = .highQualityFormat; opts.isNetworkAccessAllowed = true
        PHImageManager.default().requestImage(for: assets[index], targetSize: CGSize(width: 2200, height: 1400), contentMode: .aspectFit, options: opts) { im, _ in
            if let im { withAnimation(.easeInOut(duration: 0.5)) { currentImg = im } }
        }
    }
}
