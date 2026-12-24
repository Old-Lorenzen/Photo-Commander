import SwiftUI
import Photos

struct WelcomeHUDView: View {
    @ObservedObject var store: LibraryStore
    @Binding var isPresented: Bool
    @AppStorage("showWelcomeOnLaunch") private var showWelcomeOnLaunch = true
    var onOpenLatestRAW: () -> Void
    var onOpenMap: () -> Void

    var body: some View {
        ZStack {
            Color.black.opacity(0.68).ignoresSafeArea().onTapGesture { isPresented = false }
            VStack(spacing: 0) {
                HStack(spacing: 16) {
                    if let appIcon = NSApp.applicationIconImage {
                        Image(nsImage: appIcon).resizable().frame(width: 76, height: 76)
                    }
                    VStack(alignment: .leading, spacing: 4) {
                        HStack(alignment: .firstTextBaseline, spacing: 6) {
                            Text("PhotoCommander").font(.system(size: 28, weight: .semibold)).foregroundColor(.white)
                            Text("Studio").font(.system(size: 28, weight: .light)).foregroundColor(.orange)
                        }
                        Text("Lorenzens Fotobibliotek • \(store.assets.count) Master Photos • \(store.albumTree.count) Folders/Albums")
                            .font(.caption).foregroundColor(.secondary)
                        Text("Apple Silicon RAW Engine • À-Trous Wavelet Denoise • Lensfun Optics")
                            .font(.caption2).foregroundColor(.orange.opacity(0.85))
                    }
                    Spacer()
                }
                .padding(22)
                .background(LinearGradient(colors: [Color(white: 0.18), Color(white: 0.12)], startPoint: .top, endPoint: .bottom))

                Divider()

                HStack(spacing: 12) {
                    welcomeCard(icon: "square.grid.2x2.fill", title: "Lighttable Browser", subtitle: "Browse folders, albums & rate shots (G)") { isPresented = false }
                    welcomeCard(icon: "slider.horizontal.3", title: "Edit Latest Photo", subtitle: "Open newest RAW in Darkroom (Return)") { isPresented = false; onOpenLatestRAW() }
                    welcomeCard(icon: "map.fill", title: "Places World Map", subtitle: "Explore geotagged pins & clusters (V)") { isPresented = false; onOpenMap() }
                }
                .padding(18).background(Color(white: 0.13))

                Divider()

                HStack {
                    Toggle("Show this screen at startup", isOn: $showWelcomeOnLaunch).toggleStyle(.checkbox).font(.caption).foregroundColor(.secondary)
                    Spacer()
                    Button("Continue to Library") { isPresented = false }
                        .keyboardShortcut(.return, modifiers: []).buttonStyle(.borderedProminent).tint(.orange)
                }
                .padding(.horizontal, 20).padding(.vertical, 12).background(Color(white: 0.11))
            }
            .frame(width: 640).cornerRadius(14)
            .overlay(RoundedRectangle(cornerRadius: 14).stroke(Color.white.opacity(0.18), lineWidth: 1))
            .shadow(color: .black.opacity(0.8), radius: 30)
        }
    }

    func welcomeCard(icon: String, title: String, subtitle: String, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            VStack(alignment: .leading, spacing: 6) {
                Image(systemName: icon).font(.title2).foregroundColor(.orange)
                Text(title).font(.subheadline.bold()).foregroundColor(.white)
                Text(subtitle).font(.caption2).foregroundColor(.secondary).fixedSize(horizontal: false, vertical: true)
            }
            .padding(12).frame(maxWidth: .infinity, alignment: .leading)
            .background(Color(white: 0.18)).cornerRadius(8)
            .overlay(RoundedRectangle(cornerRadius: 8).stroke(Color.white.opacity(0.1), lineWidth: 1))
        }.buttonStyle(.plain)
    }
}
