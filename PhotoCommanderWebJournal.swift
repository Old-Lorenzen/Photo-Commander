import SwiftUI
import Photos
import CoreImage
import ImageIO
import UniformTypeIdentifiers
import AppKit

enum WebJournalTheme: String, CaseIterable, Identifiable {
    case editorialJournal = "Web Journal (Editorial Story)"
    case obsidianLightbox = "Obsidian Dark Gallery + Lightbox"
    case minimalWhite = "Minimal White Portfolio"
    var id: String { rawValue }

    var icon: String {
        switch self {
        case .editorialJournal: return "doc.richtext"
        case .obsidianLightbox: return "square.grid.3x3.fill"
        case .minimalWhite: return "photo.on.rectangle"
        }
    }
}

struct WebJournalPhotoEntry: Identifiable {
    let id: String
    let asset: PHAsset
    var caption: String
    var storyNote: String
}

struct PhotoCommanderWebJournalSheet: View {
    @ObservedObject var store: LibraryStore
    let assets: [PHAsset]
    let initialTitle: String
    var onClose: () -> Void

    @State private var journalTitle: String = ""
    @State private var journalSubtitle: String = ""
    @State private var introParagraph: String = ""
    @State private var authorName: String = "Henrik Lorenzen"
    @State private var theme: WebJournalTheme = .editorialJournal
    @State private var maxPhotoEdge: Int = 2048
    @State private var jpegQuality: Double = 0.88
    @State private var includeExif: Bool = true
    @State private var includeDates: Bool = true
    @State private var openInBrowserAfterExport: Bool = true

    @State private var entries: [WebJournalPhotoEntry] = []
    @State private var selectedEntryIndex: Int = 0
    @State private var previewThumbs: [String: NSImage] = [:]
    @State private var isExporting: Bool = false
    @State private var exportProgress: Double = 0.0

    var body: some View {
        VStack(spacing: 0) {
            HStack {
                Image(systemName: "globe").foregroundColor(.orange)
                Text("Web Journal & HTML Gallery — \(assets.count) \(assets.count == 1 ? "billede" : "billeder")")
                    .font(.system(size: 14, weight: .bold))
                Spacer()
                Button(action: onClose) {
                    Image(systemName: "xmark.circle.fill").foregroundColor(.secondary).font(.system(size: 16))
                }.buttonStyle(.plain)
            }
            .padding(.horizontal, 18).padding(.vertical, 12)
            .background(Color(red: 0.15, green: 0.16, blue: 0.18))

            Divider()

            HStack(spacing: 0) {
                leftSettingsColumn
                    .frame(width: 310)
                    .background(Color(red: 0.13, green: 0.14, blue: 0.16))

                Divider()

                rightStoryEditorColumn
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
                    .background(Color(red: 0.10, green: 0.11, blue: 0.12))
            }

            Divider()

            HStack {
                if isExporting {
                    ProgressView(value: exportProgress).progressViewStyle(.linear).tint(.orange).frame(width: 220)
                    Text("Bygger HTML-galleri (\(Int(exportProgress * 100))%)…").font(.system(size: 12)).foregroundColor(.secondary)
                }
                Spacer()
                Button("Cancel", action: onClose).keyboardShortcut(.cancelAction)
                Button(action: exportWebJournal) {
                    Label("Export Web Journal…", systemImage: "safari")
                        .font(.system(size: 12, weight: .semibold))
                }
                .buttonStyle(.borderedProminent)
                .tint(.orange)
                .disabled(isExporting || entries.isEmpty)
            }
            .padding(.horizontal, 18).padding(.vertical, 12)
            .background(Color(red: 0.15, green: 0.16, blue: 0.18))
        }
        .frame(width: 820, height: 600)
        .onAppear {
            journalTitle = initialTitle.isEmpty ? "PhotoCommander Photo Journal" : initialTitle
            journalSubtitle = Date().formatted(date: .long, time: .omitted)
            entries = assets.map { asset in
                let stem = (store.customDisplayName(for: asset) as NSString).deletingPathExtension
                return WebJournalPhotoEntry(id: asset.localIdentifier, asset: asset, caption: stem, storyNote: "")
            }
            preloadPreviewThumbs()
        }
    }

    private var leftSettingsColumn: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 13) {
                Text("TEMA & LAYOUT").font(.system(size: 10, weight: .bold)).foregroundColor(.secondary)
                ForEach(WebJournalTheme.allCases) { t in
                    HStack(spacing: 8) {
                        Image(systemName: t.icon).frame(width: 18).foregroundColor(theme == t ? .orange : .secondary)
                        Text(t.rawValue).font(.system(size: 12, weight: theme == t ? .semibold : .regular)).lineLimit(1)
                        Spacer()
                        if theme == t { Image(systemName: "checkmark").font(.system(size: 10, weight: .bold)).foregroundColor(.orange) }
                    }
                    .padding(.horizontal, 10).padding(.vertical, 7)
                    .background(theme == t ? Color.orange.opacity(0.18) : Color.white.opacity(0.04), in: RoundedRectangle(cornerRadius: 6))
                    .contentShape(Rectangle())
                    .onTapGesture { theme = t }
                }

                Divider()
                Text("JOURNAL DETALJER").font(.system(size: 10, weight: .bold)).foregroundColor(.secondary)
                TextField("Titel", text: $journalTitle).textFieldStyle(.roundedBorder).font(.system(size: 12))
                TextField("Undertitel / Sted", text: $journalSubtitle).textFieldStyle(.roundedBorder).font(.system(size: 12))
                TextField("Fotograf / Forfatter", text: $authorName).textFieldStyle(.roundedBorder).font(.system(size: 12))

                VStack(alignment: .leading, spacing: 4) {
                    Text("Introduktion / Historie (valgfri)").font(.system(size: 11)).foregroundColor(.secondary)
                    TextEditor(text: $introParagraph)
                        .font(.system(size: 11))
                        .frame(height: 64)
                        .scrollContentBackground(.hidden)
                        .padding(4)
                        .background(Color.black.opacity(0.28), in: RoundedRectangle(cornerRadius: 6))
                }

                Divider()
                Text("BILLEDKVALITET & METADATA").font(.system(size: 10, weight: .bold)).foregroundColor(.secondary)
                Picker("Max image size", selection: $maxPhotoEdge) {
                    Text("1600 px (Hurtig web)").tag(1600)
                    Text("2048 px (Standard HD)").tag(2048)
                    Text("3000 px (Retina Pro)").tag(3000)
                }.font(.system(size: 12))

                HStack {
                    Text("JPEG Quality").font(.system(size: 11))
                    Slider(value: $jpegQuality, in: 0.65...1.0, step: 0.03)
                    Text("\(Int(jpegQuality * 100))%").font(.system(size: 11)).frame(width: 34)
                }

                Toggle("Show camera & EXIF data", isOn: $includeExif).font(.system(size: 12))
                Toggle("Show capture date", isOn: $includeDates).font(.system(size: 12))
                Toggle("Open in browser after export", isOn: $openInBrowserAfterExport).font(.system(size: 12))
            }
            .padding(14)
        }
    }

    private var rightStoryEditorColumn: some View {
        VStack(spacing: 0) {
            HStack {
                Text("BILLEDER & BILLEDTEKSTER (\(entries.count))")
                    .font(.system(size: 10, weight: .bold))
                    .foregroundColor(.secondary)
                Spacer()
                Text("Edit text for each photo in your Web Journal")
                    .font(.system(size: 11))
                    .foregroundColor(.secondary)
            }
            .padding(.horizontal, 14).padding(.vertical, 9)
            .background(Color.black.opacity(0.25))

            ScrollView {
                LazyVStack(spacing: 10) {
                    ForEach(Array(entries.enumerated()), id: \.element.id) { idx, entry in
                        HStack(alignment: .top, spacing: 12) {
                            ZStack(alignment: .topLeading) {
                                if let img = previewThumbs[entry.id] {
                                    Image(nsImage: img).resizable().scaledToFill().frame(width: 110, height: 78).clipped()
                                } else {
                                    Color.white.opacity(0.08).frame(width: 110, height: 78)
                                }
                                Text("#\(idx + 1)")
                                    .font(.system(size: 9, weight: .bold))
                                    .foregroundColor(.white)
                                    .padding(.horizontal, 5).padding(.vertical, 2)
                                    .background(Color.black.opacity(0.7))
                            }
                            .cornerRadius(6)

                            VStack(alignment: .leading, spacing: 6) {
                                TextField("Billedtitel / Caption", text: $entries[idx].caption)
                                    .textFieldStyle(.roundedBorder)
                                    .font(.system(size: 12, weight: .medium))

                                TextField("Historienote eller beskrivelse under billedet (valgfri)...", text: $entries[idx].storyNote)
                                    .textFieldStyle(.roundedBorder)
                                    .font(.system(size: 11))
                            }
                        }
                        .padding(10)
                        .background(selectedEntryIndex == idx ? Color.white.opacity(0.08) : Color.white.opacity(0.03), in: RoundedRectangle(cornerRadius: 8))
                        .onTapGesture { selectedEntryIndex = idx }
                    }
                }
                .padding(12)
            }
        }
    }

    private func preloadPreviewThumbs() {
        let opts = PHImageRequestOptions()
        opts.deliveryMode = .opportunistic
        opts.resizeMode = .fast
        for asset in assets.prefix(40) {
            PHImageManager.default().requestImage(for: asset, targetSize: CGSize(width: 260, height: 200), contentMode: .aspectFill, options: opts) { img, _ in
                if let img = img {
                    DispatchQueue.main.async { self.previewThumbs[asset.localIdentifier] = img }
                }
            }
        }
    }

    private func exportWebJournal() {
        let panel = NSSavePanel()
        panel.title = "Export Web Journal Folder"
        panel.prompt = "Create Web Journal"
        let cleanSlug = journalTitle.replacingOccurrences(of: "/", with: "-").trimmingCharacters(in: .whitespacesAndNewlines)
        panel.nameFieldStringValue = cleanSlug.isEmpty ? "PhotoCommander_Web_Journal" : cleanSlug
        guard panel.runModal() == .OK, let folderURL = panel.url else { return }

        isExporting = true
        exportProgress = 0.02

        let snapEntries = entries
        let snapTitle = journalTitle
        let snapSub = journalSubtitle
        let snapIntro = introParagraph
        let snapAuthor = authorName
        let snapTheme = theme
        let snapEdge = maxPhotoEdge
        let snapQuality = jpegQuality
        let snapExif = includeExif
        let snapDates = includeDates
        let openAfter = openInBrowserAfterExport

        Task {
            let photosDir = folderURL.appendingPathComponent("photos", isDirectory: true)
            let thumbsDir = folderURL.appendingPathComponent("thumbs", isDirectory: true)
            try? FileManager.default.createDirectory(at: photosDir, withIntermediateDirectories: true)
            try? FileManager.default.createDirectory(at: thumbsDir, withIntermediateDirectories: true)

            var renderedRecords: [WebJournalHTMLBuilder.RenderedSlideRecord] = []
            let colorSpace = CGColorSpace(name: CGColorSpace.sRGB) ?? CGColorSpaceCreateDeviceRGB()

            for (idx, item) in snapEntries.enumerated() {
                await MainActor.run { exportProgress = Double(idx) / Double(max(1, snapEntries.count)) }
                let numStr = String(format: "%03d", idx + 1)
                let photoRel = "photos/photo_\(numStr).jpg"
                let thumbRel = "thumbs/thumb_\(numStr).jpg"
                let photoOut = folderURL.appendingPathComponent(photoRel)
                let thumbOut = folderURL.appendingPathComponent(thumbRel)

                let rec = (item.asset.localIdentifier == store.selectedAsset?.localIdentifier) ? store.recipe : (store.loadSidecar(for: item.asset.localIdentifier) ?? EditRecipe())
                let meta = await renderWebAssetPair(
                    asset: item.asset, recipe: rec, maxEdge: snapEdge, quality: snapQuality,
                    photoURL: photoOut, thumbURL: thumbOut, colorSpace: colorSpace
                )
                if meta.success {
                    let df = DateFormatter(); df.dateStyle = .medium; df.timeStyle = .none
                    let dateText = snapDates ? (item.asset.creationDate.map { df.string(from: $0) } ?? "") : ""
                    renderedRecords.append(.init(
                        photoPath: photoRel,
                        thumbPath: thumbRel,
                        caption: item.caption,
                        storyNote: item.storyNote,
                        dateText: dateText,
                        exifText: snapExif ? meta.exifSummary : "",
                        width: meta.width,
                        height: meta.height
                    ))
                }
            }

            let html = WebJournalHTMLBuilder.buildHTML(
                title: snapTitle, subtitle: snapSub, intro: snapIntro, author: snapAuthor,
                theme: snapTheme, records: renderedRecords
            )
            let indexURL = folderURL.appendingPathComponent("index.html")
            try? html.write(to: indexURL, atomically: true, encoding: .utf8)

            await MainActor.run {
                self.isExporting = false
                store.statusText = "Web Journal eksporteret (\(renderedRecords.count) billeder)"
                if openAfter {
                    NSWorkspace.shared.open(indexURL)
                } else {
                    NSWorkspace.shared.activateFileViewerSelecting([indexURL])
                }
                onClose()
            }
        }
    }

    private struct WebRenderMeta {
        var success: Bool
        var exifSummary: String
        var width: Int
        var height: Int
    }

    private func renderWebAssetPair(
        asset: PHAsset, recipe: EditRecipe, maxEdge: Int, quality: Double,
        photoURL: URL, thumbURL: URL, colorSpace: CGColorSpace
    ) async -> WebRenderMeta {
        await withCheckedContinuation { cont in
            let req = PHContentEditingInputRequestOptions()
            req.isNetworkAccessAllowed = true
            asset.requestContentEditingInput(with: req) { input, _ in
                guard let masterURL = input?.fullSizeImageURL,
                      let fullCI = store.loadSourceImage(from: masterURL, recipe: recipe) else {
                    cont.resume(returning: WebRenderMeta(success: false, exifSummary: "", width: 0, height: 0))
                    return
                }

                var exifParts: [String] = []
                if let src = CGImageSourceCreateWithURL(masterURL as CFURL, nil),
                   let props = CGImageSourceCopyPropertiesAtIndex(src, 0, nil) as? [CFString: Any] {
                    if let tiff = props[kCGImagePropertyTIFFDictionary] as? [CFString: Any],
                       let model = tiff[kCGImagePropertyTIFFModel] as? String {
                        exifParts.append(model.trimmingCharacters(in: .whitespaces))
                    }
                    if let exif = props[kCGImagePropertyExifDictionary] as? [CFString: Any] {
                        if let focal = exif[kCGImagePropertyExifFocalLength] as? Double {
                            exifParts.append("\(Int(focal.rounded()))mm")
                        }
                        if let fNum = exif[kCGImagePropertyExifFNumber] as? Double {
                            exifParts.append(String(format: "f/%.1f", fNum))
                        }
                        if let exp = exif[kCGImagePropertyExifExposureTime] as? Double, exp > 0 {
                            exifParts.append(exp < 1.0 ? "1/\(Int((1.0 / exp).rounded()))s" : String(format: "%.1fs", exp))
                        }
                        if let isos = exif[kCGImagePropertyExifISOSpeedRatings] as? [Int], let iso = isos.first {
                            exifParts.append("ISO \(iso)")
                        }
                    }
                }

                let filtered = store.renderFullEditedCIImage(fullCI: fullCI, effURL: masterURL, recipe: recipe, assetID: asset.localIdentifier, longEdge: 0, sixteenBit: false, displayP3: false)
                let ext = filtered.extent.integral
                let longSide = max(ext.width, ext.height)
                let scale = longSide > CGFloat(maxEdge) ? (CGFloat(maxEdge) / longSide) : 1.0
                let scaledFull = scale < 0.999 ? filtered.transformed(by: CGAffineTransform(scaleX: scale, y: scale)) : filtered
                let fullExt = scaledFull.extent.integral

                let thumbScale = longSide > 640 ? (640.0 / longSide) : 1.0
                let scaledThumb = thumbScale < 0.999 ? filtered.transformed(by: CGAffineTransform(scaleX: thumbScale, y: thumbScale)) : filtered
                let thumbExt = scaledThumb.extent.integral

                do {
                    try store.ciContext.writeJPEGRepresentation(
                        of: scaledFull.cropped(to: fullExt), to: photoURL, colorSpace: colorSpace,
                        options: [kCGImageDestinationLossyCompressionQuality as CIImageRepresentationOption: quality]
                    )
                    try store.ciContext.writeJPEGRepresentation(
                        of: scaledThumb.cropped(to: thumbExt), to: thumbURL, colorSpace: colorSpace,
                        options: [kCGImageDestinationLossyCompressionQuality as CIImageRepresentationOption: 0.80]
                    )
                    cont.resume(returning: WebRenderMeta(
                        success: true,
                        exifSummary: exifParts.joined(separator: "  •  "),
                        width: Int(fullExt.width),
                        height: Int(fullExt.height)
                    ))
                } catch {
                    cont.resume(returning: WebRenderMeta(success: false, exifSummary: "", width: 0, height: 0))
                }
            }
        }
    }
}

enum WebJournalHTMLBuilder {
    struct RenderedSlideRecord {
        let photoPath: String
        let thumbPath: String
        let caption: String
        let storyNote: String
        let dateText: String
        let exifText: String
        let width: Int
        let height: Int
    }

    static func esc(_ s: String) -> String {
        s.replacingOccurrences(of: "&", with: "&amp;")
            .replacingOccurrences(of: "<", with: "&lt;")
            .replacingOccurrences(of: ">", with: "&gt;")
            .replacingOccurrences(of: "\"", with: "&quot;")
    }

    static func buildHTML(title: String, subtitle: String, intro: String, author: String, theme: WebJournalTheme, records: [RenderedSlideRecord]) -> String {
        let isLight = (theme == .minimalWhite)
        let isEditorial = (theme == .editorialJournal)
        let bg = isLight ? "#fafaf8" : "#111215"
        let fg = isLight ? "#1a1a1c" : "#f2f2f5"
        let muted = isLight ? "#666870" : "#9699a4"
        let cardBg = isLight ? "#ffffff" : "#1a1c20"

        var itemsHTML = ""
        for (i, r) in records.enumerated() {
            let metaLine = [r.dateText, r.exifText].filter { !$0.isEmpty }.joined(separator: "  —  ")
            if isEditorial {
                itemsHTML += """
                <article class="story-entry">
                  <a href="\(esc(r.photoPath))" class="lb-trigger" data-idx="\(i)">
                    <img src="\(esc(r.photoPath))" alt="\(esc(r.caption))" loading="lazy">
                  </a>
                  <div class="entry-meta">
                    <h2>\(esc(r.caption))</h2>
                    \(metaLine.isEmpty ? "" : "<p class=\"exif\">\(esc(metaLine))</p>")
                    \(r.storyNote.isEmpty ? "" : "<p class=\"note\">\(esc(r.storyNote))</p>")
                  </div>
                </article>\n
                """
            } else {
                itemsHTML += """
                <figure class="grid-card">
                  <a href="\(esc(r.photoPath))" class="lb-trigger" data-idx="\(i)">
                    <img src="\(esc(r.thumbPath))" alt="\(esc(r.caption))" loading="lazy">
                  </a>
                  <figcaption>
                    <strong>\(esc(r.caption))</strong>
                    \(metaLine.isEmpty ? "" : "<span>\(esc(metaLine))</span>")
                  </figcaption>
                </figure>\n
                """
            }
        }

        let jsSlides = records.map { r in
            let meta = [r.dateText, r.exifText].filter { !$0.isEmpty }.joined(separator: " • ")
            return "{src:\"\(esc(r.photoPath))\",cap:\"\(esc(r.caption))\",meta:\"\(esc(meta))\"}"
        }.joined(separator: ",")

        return """
        <!doctype html>
        <html lang="da">
        <head>
        <meta charset="utf-8"><meta name="viewport" content="width=device-width,initial-scale=1">
        <title>\(esc(title))</title>
        <style>
        *{box-sizing:border-box;margin:0;padding:0}
        body{background:\(bg);color:\(fg);font-family:-apple-system,BlinkMacSystemFont,"Segoe UI",Roboto,sans-serif;line-height:1.6}
        header{max-width:1100px;margin:0 auto;padding:56px 24px 32px;text-align:center}
        header h1{font-size:clamp(28px,4vw,44px);font-weight:700;letter-spacing:-0.02em}
        header .sub{color:\(muted);text-transform:uppercase;letter-spacing:0.14em;font-size:12px;margin-top:8px}
        header .intro{max-width:680px;margin:20px auto 0;color:\(muted);font-size:16px}
        main{max-width:\(isEditorial ? "920px" : "1360px");margin:0 auto;padding:12px 24px 72px}
        .story-entry{margin-bottom:64px}
        .story-entry img{width:100%;height:auto;border-radius:6px;display:block;box-shadow:0 18px 44px rgba(0,0,0,0.35)}
        .entry-meta{padding-top:14px}
        .entry-meta h2{font-size:18px;font-weight:600}
        .entry-meta .exif{color:\(muted);font-size:12px;margin-top:3px}
        .entry-meta .note{margin-top:8px;font-size:15px;opacity:0.9}
        .gallery-grid{display:grid;grid-template-columns:repeat(auto-fill,minmax(280px,1fr));gap:18px}
        .grid-card{background:\(cardBg);border-radius:8px;overflow:hidden;box-shadow:0 8px 24px rgba(0,0,0,0.2)}
        .grid-card img{width:100%;aspect-ratio:4/3;object-fit:cover;display:block;transition:transform .25s}
        .grid-card:hover img{transform:scale(1.03)}
        figcaption{padding:10px 12px;font-size:13px}
        figcaption strong{display:block;white-space:nowrap;overflow:hidden;text-overflow:ellipsis}
        figcaption span{display:block;color:\(muted);font-size:11px;margin-top:2px}
        footer{text-align:center;padding:28px;color:\(muted);font-size:12px;border-top:1px solid rgba(128,128,128,0.16)}
        #lb{position:fixed;inset:0;background:rgba(0,0,0,0.94);display:none;align-items:center;justify-content:center;flex-direction:column;z-index:999;padding:24px}
        #lb.open{display:flex}
        #lb img{max-width:92vw;max-height:80vh;border-radius:4px}
        #lb .cap{color:#fff;margin-top:12px;font-size:15px;font-weight:600}
        #lb .meta{color:#aaa;font-size:12px;margin-top:3px}
        #lb button{position:fixed;top:18px;right:24px;background:rgba(255,255,255,0.14);border:0;color:#fff;font-size:20px;width:38px;height:38px;border-radius:50%;cursor:pointer}
        </style>
        </head>
        <body>
        <header>
          <h1>\(esc(title))</h1>
          <div class="sub">\(esc(subtitle))\(author.isEmpty ? "" : "  •  \(esc(author))")</div>
          \(intro.isEmpty ? "" : "<p class=\"intro\">\(esc(intro))</p>")
        </header>
        <main class="\(isEditorial ? "editorial-list" : "gallery-grid")">
        \(itemsHTML)
        </main>
        <footer>Generated by Photo Commander  •  \(records.count) Photographs</footer>
        <div id="lb"><button onclick="closeLB()">×</button><img id="lb-img"><div class="cap" id="lb-cap"></div><div class="meta" id="lb-meta"></div></div>
        <script>
        const slides=[\(jsSlides)];let cur=0;
        const lb=document.getElementById('lb'),im=document.getElementById('lb-img'),cp=document.getElementById('lb-cap'),mt=document.getElementById('lb-meta');
        function showLB(i){cur=(i+slides.length)%slides.length;im.src=slides[cur].src;cp.textContent=slides[cur].cap;mt.textContent=slides[cur].meta;lb.classList.add('open')}
        function closeLB(){lb.classList.remove('open')}
        document.querySelectorAll('.lb-trigger').forEach(a=>a.addEventListener('click',e=>{e.preventDefault();showLB(+a.dataset.idx)}));
        lb.addEventListener('click',e=>{if(e.target===lb)closeLB()});
        window.addEventListener('keydown',e=>{if(!lb.classList.contains('open'))return;if(e.key==='Escape')closeLB();if(e.key==='ArrowRight')showLB(cur+1);if(e.key==='ArrowLeft')showLB(cur-1)});
        </script>
        </body></html>
        """
    }
}
