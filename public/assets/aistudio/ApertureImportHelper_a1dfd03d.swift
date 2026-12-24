import SwiftUI
import Photos
import AppKit

final class ImportDestinationState: ObservableObject {
    @Published var mode: Int = 0 // 0 = Alle Fotos, 1 = Eksisterende album, 2 = Nyt album
    @Published var selectedAlbumID: String = ""
    @Published var newAlbumName: String = ""
    let albums: [(id: String, title: String)]

    init(defaultAlbumID: String?) {
        var list: [(String, String)] = []
        let res = PHAssetCollection.fetchAssetCollections(with: .album, subtype: .albumRegular, options: nil)
        res.enumerateObjects { col, _, _ in list.append((col.localIdentifier, col.localizedTitle ?? "Album")) }
        self.albums = list.sorted { $0.1.localizedCaseInsensitiveCompare($1.1) == .orderedAscending }
        if let def = defaultAlbumID, list.contains(where: { $0.0 == def }) {
            self.mode = 1; self.selectedAlbumID = def
        } else if let first = self.albums.first {
            self.selectedAlbumID = first.id
        }
    }
}

struct ImportDestinationView: View {
    @ObservedObject var state: ImportDestinationState
    var body: some View {
        HStack(spacing: 12) {
            Text("Destination:").font(.headline)
            Picker("", selection: $state.mode) {
                Text("Kun Alle Fotos").tag(0)
                Text("Eksisterende album").tag(1)
                Text("Opret nyt album").tag(2)
            }.labelsHidden().frame(width: 170)
            if state.mode == 1 {
                Picker("", selection: $state.selectedAlbumID) {
                    ForEach(state.albums, id: \.id) { a in Text(a.title).tag(a.id) }
                }.labelsHidden().frame(width: 210)
            } else if state.mode == 2 {
                TextField("Navn på nyt album...", text: $state.newAlbumName).textFieldStyle(.roundedBorder).frame(width: 210)
            }
        }.padding(12).frame(width: 620, height: 54)
    }
}
