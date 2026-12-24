struct SurveyThumbImageView: View {
    let asset: PHAsset
    @State private var img: NSImage? = nil

    var body: some View {
        Group {
            if let img {
                Image(nsImage: img).resizable().aspectRatio(contentMode: .fit)
            } else {
                ProgressView().tint(.white)
            }
        }
        .onAppear {
            let opts = PHImageRequestOptions(); opts.deliveryMode = .opportunistic; opts.isNetworkAccessAllowed = true
            PHImageManager.default().requestImage(for: asset, targetSize: CGSize(width: 900, height: 900), contentMode: .aspectFit, options: opts) { res, _ in
                if let res { DispatchQueue.main.async { self.img = res } }
            }
        }
    }
}

import SwiftUI
import Photos

struct SurveyModeOverlayView: View {
    @ObservedObject var store: LibraryStore
    @Binding var isPresented: Bool
    @State private var surveyIDs: [String] = []

    var surveyAssets: [PHAsset] {
        store.assets.filter { surveyIDs.contains($0.localIdentifier) }
    }

    var body: some View {
        VStack(spacing: 0) {
            HStack {
                Label("Survey Mode (\(surveyAssets.count) billeder)", systemImage: "square.grid.2x2")
                    .font(.headline)
                Spacer()
                Button("Luk Survey (Esc)") { isPresented = false }
                    .keyboardShortcut(.escape, modifiers: [])
                    .buttonStyle(.borderedProminent)
            }
            .padding(12)
            .background(Color(NSColor.windowBackgroundColor))

            Divider()

            if surveyAssets.isEmpty {
                ContentUnavailableView("Markér 2–6 billeder i gitteret først", systemImage: "photo.on.rectangle.angled")
            } else {
                let cols = Array(repeating: GridItem(.flexible(), spacing: 12), count: min(3, max(1, surveyAssets.count)))
                ScrollView {
                    LazyVGrid(columns: cols, spacing: 12) {
                        ForEach(surveyAssets, id: \.localIdentifier) { asset in
                            VStack(spacing: 8) {
                                SurveyThumbImageView(asset: asset)
                                    .frame(maxHeight: 340)
                                    .background(Color.black)
                                    .cornerRadius(8)

                                HStack(spacing: 6) {
                                    ForEach(1...5, id: \.self) { star in
                                        Button {
                                            store.selectAsset(asset)
                                            store.setRating(star)
                                        } label: {
                                            let r = store.assetRatingsCache[asset.localIdentifier] ?? 0
                                            Image(systemName: star <= r ? "star.fill" : "star")
                                                .foregroundColor(star <= r ? .yellow : .secondary)
                                        }
                                        .buttonStyle(.plain)
                                    }
                                    Spacer()
                                    Button {
                                        surveyIDs.removeAll { $0 == asset.localIdentifier }
                                    } label: {
                                        Label("Fravælg", systemImage: "xmark.circle")
                                            .font(.caption)
                                    }
                                    .buttonStyle(.bordered)
                                    .controlSize(.small)
                                }
                                .padding(.horizontal, 6)
                            }
                            .padding(8)
                            .background(Color.primary.opacity(0.06))
                            .cornerRadius(10)
                        }
                    }
                    .padding(16)
                }
            }
        }
        .background(Color(NSColor.underPageBackgroundColor))
        .onAppear {
            let picked = Array(store.selectedAssetIDs)
            if picked.count >= 2 {
                surveyIDs = Array(picked.prefix(6))
            } else {
                surveyIDs = Array(store.assets.prefix(4).map(\.localIdentifier))
            }
        }
    }
}

struct ProToolsSheetView: View {
    @ObservedObject var store: LibraryStore
    @Binding var isPresented: Bool
    @State private var hourOffset: Double = 0
    @State private var placeQuery: String = ""
    @State private var watermarkText: String = "© Henrik"
    @State private var watermarkOpacity: Double = 0.75

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            Text("Biblioteks- & Eksportværktøjer")
                .font(.title3.bold())

            GroupBox("Juster Dato & Klokkeslæt") {
                VStack(alignment: .leading, spacing: 8) {
                    Text("Tidsforskydning: \(Int(hourOffset)) timer")
                    Slider(value: $hourOffset, in: -24...24, step: 1)
                    Button("Anvend på valgte billeder") {
                        store.shiftDateForSelectedAssets(hours: hourOffset)
                    }
                    .buttonStyle(.borderedProminent)
                }
                .padding(6)
            }

            GroupBox("Tilføj / Ret GPS-placering") {
                HStack(spacing: 8) {
                    TextField("Bynavn eller sted (f.eks. Dubai)", text: $placeQuery)
                    Button("Sæt GPS") {
                        store.assignLocationByPlaceName(placeQuery)
                    }
                }
                .padding(6)
            }

            GroupBox("Eksportér med Vandmærke") {
                VStack(alignment: .leading, spacing: 8) {
                    TextField("Vandmærketekst", text: $watermarkText)
                    HStack {
                        Text("Gennemsigtighed: \(Int(watermarkOpacity * 100))%")
                        Slider(value: $watermarkOpacity, in: 0.15...1.0)
                    }
                    Button("Eksportér JPEG med vandmærke...") {
                        store.exportSelectedWithWatermark(watermarkText, opacity: watermarkOpacity)
                    }
                }
                .padding(6)
            }

            HStack {
                Button("Find dubletter i aktuelt album") {
                    store.findAndSelectDuplicates()
                    isPresented = false
                }
                Spacer()
                Button("Close") { isPresented = false }
                    .keyboardShortcut(.cancelAction)
            }
        }
        .padding(20)
        .frame(width: 460)
    }
}
