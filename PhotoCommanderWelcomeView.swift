import SwiftUI
import Photos

struct WelcomeHUDView: View {
    @ObservedObject var store: LibraryStore
    @Binding var isPresented: Bool
    @AppStorage("showWelcomeOnLaunch") private var showWelcomeOnLaunch = true
    @State private var appeared = false
    @State private var glowPulse = false
    @State private var hoveredCard: String? = nil
    @State private var totalLibraryAssets: Int = 0
    var onOpenLatestRAW: () -> Void
    var onOpenMap: () -> Void

    private var mascotImage: NSImage? {
        if let url = Bundle.main.url(forResource: "welcome_mascot", withExtension: "png"),
           let img = NSImage(contentsOf: url) {
            return img
        }
        return NSImage(contentsOfFile: "/Volumes/Master Foto Drive/Photo Commander/welcome_mascot.png")
    }

    private var totalAlbumNodes: Int {
        func count(_ nodes: [SidebarNode]) -> Int {
            nodes.reduce(0) { $0 + 1 + count($1.children ?? []) }
        }
        return count(store.albumTree)
    }

    var body: some View {
        ZStack {
            Color.black.opacity(appeared ? 0.68 : 0.0).ignoresSafeArea().onTapGesture { isPresented = false }
            VStack(spacing: 0) {
                ZStack(alignment: .bottomLeading) {
                    if let mascot = mascotImage {
                        Image(nsImage: mascot)
                            .resizable()
                            .aspectRatio(contentMode: .fill)
                            .frame(width: 640, height: 295, alignment: .top)
                            .scaleEffect(appeared ? 1.0 : 1.04)
                            .clipped()
                            .overlay(
                                LinearGradient(
                                    colors: [
                                        Color.black.opacity(0.0),
                                        Color.black.opacity(0.45),
                                        Color(white: 0.12).opacity(0.98)
                                    ],
                                    startPoint: .top,
                                    endPoint: .bottom
                                )
                            )
                    } else {
                        LinearGradient(colors: [Color(white: 0.18), Color(white: 0.12)], startPoint: .top, endPoint: .bottom)
                            .frame(height: 120)
                    }

                    HStack(spacing: 14) {
                        if let appIcon = NSApp.applicationIconImage {
                            Image(nsImage: appIcon)
                                .resizable()
                                .frame(width: 58, height: 58)
                                .shadow(color: .black.opacity(0.7), radius: 6)
                        }
                        VStack(alignment: .leading, spacing: 3) {
                            HStack(alignment: .firstTextBaseline, spacing: 6) {
                                Text("PhotoCommander").font(.system(size: 26, weight: .semibold)).foregroundColor(.white)
                                Text("Studio")
                                    .font(.system(size: 26, weight: .light))
                                    .foregroundColor(.orange)
                                    .shadow(color: .orange.opacity(glowPulse ? 0.55 : 0.15), radius: glowPulse ? 8 : 2)
                            }
                            Text("Lorenzen Photo Library • \(totalLibraryAssets > 0 ? totalLibraryAssets.formatted() : "…") Master Photos • \(totalAlbumNodes) Folders/Albums")
                                .font(.caption).foregroundColor(.white.opacity(0.85))
                            Text("Apple Silicon RAW Engine • À-Trous Wavelet Denoise • Optical Lens Profiles")
                                .font(.caption2).foregroundColor(.orange)
                        }
                        Spacer()
                    }
                    .padding(.horizontal, 22)
                    .padding(.bottom, 16)
                }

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
            .scaleEffect(appeared ? 1.0 : 0.95)
            .opacity(appeared ? 1.0 : 0.0)
            .offset(y: appeared ? 0 : 10)
        }
        .onAppear {
            withAnimation(.spring(response: 0.36, dampingFraction: 0.84)) {
                appeared = true
            }
            withAnimation(.easeInOut(duration: 2.2).repeatForever(autoreverses: true)) {
                glowPulse = true
            }
            if totalLibraryAssets == 0 {
                DispatchQueue.global(qos: .utility).async {
                    let count = PHAsset.fetchAssets(with: nil).count
                    DispatchQueue.main.async { totalLibraryAssets = count }
                }
            }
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
            .background(Color(white: hoveredCard == title ? 0.23 : 0.18)).cornerRadius(8)
            .overlay(RoundedRectangle(cornerRadius: 8).stroke(hoveredCard == title ? Color.orange.opacity(0.65) : Color.white.opacity(0.1), lineWidth: 1))
            .scaleEffect(hoveredCard == title ? 1.02 : 1.0)
            .offset(y: hoveredCard == title ? -2 : 0)
            .animation(.easeOut(duration: 0.16), value: hoveredCard)
        }
        .buttonStyle(.plain)
        .onHover { isOver in hoveredCard = isOver ? title : nil }
    }
}
