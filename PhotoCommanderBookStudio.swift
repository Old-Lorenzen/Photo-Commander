import SwiftUI
import Photos
import PDFKit
import CoreImage
import UniformTypeIdentifiers
import AppKit

enum BookPageFormat: String, CaseIterable, Identifiable {
    case landscapeBook = "Photo Book (11×8.5\")"
    case squareArt = "Square Art Book (10×10\")"
    case a4Portrait = "A4 Portrait (Contact Sheet)"
    case a4Landscape = "A4 Landscape"
    var id: String { rawValue }

    var pointSize: CGSize {
        switch self {
        case .landscapeBook: return CGSize(width: 792, height: 612)
        case .squareArt: return CGSize(width: 720, height: 720)
        case .a4Portrait: return CGSize(width: 595, height: 842)
        case .a4Landscape: return CGSize(width: 842, height: 595)
        }
    }
}

enum BookPaperTheme: String, CaseIterable, Identifiable {
    case galleryWhite = "Gallery White"
    case warmCream = "Archival Cream"
    case obsidianDark = "Obsidian Dark"
    var id: String { rawValue }

    var bgColor: NSColor {
        switch self {
        case .galleryWhite: return NSColor(calibratedRed: 0.99, green: 0.99, blue: 0.99, alpha: 1)
        case .warmCream: return NSColor(calibratedRed: 0.96, green: 0.94, blue: 0.89, alpha: 1)
        case .obsidianDark: return NSColor(calibratedRed: 0.10, green: 0.11, blue: 0.12, alpha: 1)
        }
    }

    var textColor: NSColor {
        switch self {
        case .galleryWhite, .warmCream: return NSColor(calibratedWhite: 0.14, alpha: 1)
        case .obsidianDark: return NSColor(calibratedWhite: 0.92, alpha: 1)
        }
    }

    var secondaryTextColor: NSColor {
        switch self {
        case .galleryWhite, .warmCream: return NSColor(calibratedWhite: 0.45, alpha: 1)
        case .obsidianDark: return NSColor(calibratedWhite: 0.62, alpha: 1)
        }
    }
}

enum BookPageTemplate: String, CaseIterable, Identifiable {
    case cover = "Cover Page"
    case oneUp = "1-Up Hero"
    case fullBleed = "Full-Bleed Spread"
    case twoUp = "2-Up Side-by-Side"
    case threeUpEditorial = "3-Up Editorial"
    case fourUp = "4-Up Quad"
    case contact3x4 = "Contact Sheet (3×4)"
    case contact4x5 = "Contact Sheet (4×5)"
    var id: String { rawValue }

    var slotCount: Int {
        switch self {
        case .cover, .oneUp, .fullBleed: return 1
        case .twoUp: return 2
        case .threeUpEditorial: return 3
        case .fourUp: return 4
        case .contact3x4: return 12
        case .contact4x5: return 20
        }
    }

    func slotRects(in pageSize: CGSize, margin: CGFloat) -> [CGRect] {
        let w = pageSize.width
        let h = pageSize.height
        let innerW = max(80, w - margin * 2)
        let innerH = max(80, h - margin * 2 - 28)
        let gap: CGFloat = (self == .contact3x4 || self == .contact4x5) ? 14 : 16

        switch self {
        case .cover:
            return [CGRect(x: margin + innerW * 0.12, y: margin + innerH * 0.24, width: innerW * 0.76, height: innerH * 0.66)]
        case .fullBleed:
            return [CGRect(x: 0, y: 0, width: w, height: h)]
        case .oneUp:
            return [CGRect(x: margin, y: margin + 24, width: innerW, height: innerH)]
        case .twoUp:
            let colW = (innerW - gap) * 0.5
            return [
                CGRect(x: margin, y: margin + 24, width: colW, height: innerH),
                CGRect(x: margin + colW + gap, y: margin + 24, width: colW, height: innerH)
            ]
        case .threeUpEditorial:
            let leftW = innerW * 0.58 - gap * 0.5
            let rightW = innerW * 0.42 - gap * 0.5
            let halfH = (innerH - gap) * 0.5
            return [
                CGRect(x: margin, y: margin + 24, width: leftW, height: innerH),
                CGRect(x: margin + leftW + gap, y: margin + 24 + halfH + gap, width: rightW, height: halfH),
                CGRect(x: margin + leftW + gap, y: margin + 24, width: rightW, height: halfH)
            ]
        case .fourUp:
            let colW = (innerW - gap) * 0.5
            let rowH = (innerH - gap) * 0.5
            return [
                CGRect(x: margin, y: margin + 24 + rowH + gap, width: colW, height: rowH),
                CGRect(x: margin + colW + gap, y: margin + 24 + rowH + gap, width: colW, height: rowH),
                CGRect(x: margin, y: margin + 24, width: colW, height: rowH),
                CGRect(x: margin + colW + gap, y: margin + 24, width: colW, height: rowH)
            ]
        case .contact3x4, .contact4x5:
            let cols = (self == .contact3x4) ? 3 : 4
            let rows = (self == .contact3x4) ? 4 : 5
            let cellW = (innerW - gap * CGFloat(cols - 1)) / CGFloat(cols)
            let cellH = (innerH - gap * CGFloat(rows - 1)) / CGFloat(rows)
            var rects: [CGRect] = []
            for r in 0..<rows {
                for c in 0..<cols {
                    let x = margin + CGFloat(c) * (cellW + gap)
                    let y = margin + 24 + CGFloat(rows - 1 - r) * (cellH + gap)
                    rects.append(CGRect(x: x, y: y, width: cellW, height: cellH))
                }
            }
            return rects
        }
    }
}

struct BookPageModel: Identifiable, Equatable {
    let id = UUID()
    var template: BookPageTemplate
    var assetIDs: [String]
    var caption: String = ""
}

struct PhotoCommanderBookStudioView: View {
    @ObservedObject var store: LibraryStore
    let assets: [PHAsset]
    let initialTitle: String
    var onClose: () -> Void

    @State private var bookTitle: String = ""
    @State private var bookSubtitle: String = ""
    @State private var pageFormat: BookPageFormat = .landscapeBook
    @State private var paperTheme: BookPaperTheme = .galleryWhite
    @State private var defaultLayoutMode: Int = 0 // 0 = Photo Book, 1 = Contact Sheet (3x4), 2 = Contact Sheet (4x5)
    @State private var marginPt: Double = 36.0
    @State private var showFilenames: Bool = true
    @State private var showPageNumbers: Bool = true
    @State private var cropToFillSlots: Bool = false

    @State private var pages: [BookPageModel] = []
    @State private var selectedPageIndex: Int = 0
    @State private var thumbCache: [String: NSImage] = [:]
    @State private var assetLookup: [String: PHAsset] = [:]
    @State private var isExportingPDF: Bool = false
    @State private var exportProgress: Double = 0.0

    var body: some View {
        VStack(spacing: 0) {
            bookTopToolbar
            HStack(spacing: 0) {
                leftPageListSidebar
                    .frame(width: 195)
                    .background(Color(red: 0.13, green: 0.14, blue: 0.16))
                    .overlay(Rectangle().fill(Color.black.opacity(0.55)).frame(width: 1), alignment: .trailing)

                centerPageCanvas
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
                    .background(Color(red: 0.09, green: 0.10, blue: 0.11))

                rightPageInspector
                    .frame(width: 265)
                    .background(Color(red: 0.14, green: 0.15, blue: 0.17))
                    .overlay(Rectangle().fill(Color.black.opacity(0.55)).frame(width: 1), alignment: .leading)
            }
        }
        .overlay {
            if isExportingPDF {
                ZStack {
                    Color.black.opacity(0.75).ignoresSafeArea()
                    VStack(spacing: 14) {
                        ProgressView(value: exportProgress).progressViewStyle(.linear).tint(.orange).frame(width: 260)
                        Text(String(format: L("Generating print-ready 300 DPI PDF (%d%%)…"), Int(exportProgress * 100)))
                            .font(.system(size: 13, weight: .semibold)).foregroundColor(.white)
                    }
                    .padding(24)
                    .background(Color(red: 0.15, green: 0.16, blue: 0.18), in: RoundedRectangle(cornerRadius: 14))
                }
            }
        }
        .onAppear {
            bookTitle = initialTitle.isEmpty ? "Photo Commander Photo Book" : initialTitle
            bookSubtitle = Date().formatted(date: .long, time: .omitted)
            var map: [String: PHAsset] = [:]
            for a in assets { map[a.localIdentifier] = a }
            assetLookup = map
            rebuildPages()
            preloadThumbnails()
        }
    }

    private var leftPageListSidebar: some View {
        VStack(spacing: 0) {
            HStack {
                Text(String(format: L("PAGES (%d)"), pages.count))
                    .font(.system(size: 10, weight: .bold))
                    .foregroundColor(.secondary)
                Spacer()
                Button(action: addBlankPage) {
                    Image(systemName: "plus").font(.system(size: 11, weight: .bold))
                }.buttonStyle(.plain).help(L("Add new page"))
            }
            .padding(.horizontal, 12).padding(.vertical, 8)
            .background(Color.black.opacity(0.25))

            ScrollView {
                LazyVStack(spacing: 10) {
                    ForEach(Array(pages.enumerated()), id: \.element.id) { idx, page in
                        VStack(spacing: 4) {
                            BookPagePreviewRenderer(
                                store: store, page: page, pageIndex: idx, totalPages: pages.count,
                                format: pageFormat, theme: paperTheme, margin: marginPt,
                                bookTitle: bookTitle, bookSubtitle: bookSubtitle,
                                showFilenames: showFilenames, showPageNumbers: showPageNumbers,
                                cropToFill: cropToFillSlots, thumbCache: thumbCache, assetLookup: assetLookup,
                                isThumbnail: true
                            )
                            .frame(width: 148, height: 148 * (pageFormat.pointSize.height / pageFormat.pointSize.width))
                            .cornerRadius(4)
                            .overlay(RoundedRectangle(cornerRadius: 4).stroke(selectedPageIndex == idx ? Color.orange : Color.white.opacity(0.2), lineWidth: selectedPageIndex == idx ? 2.2 : 0.8))
                            .shadow(color: .black.opacity(0.5), radius: 6, y: 3)

                            Text(idx == 0 && page.template == .cover ? L("Cover") : String(format: L("Page %d"), idx + 1))
                                .font(.system(size: 10, weight: selectedPageIndex == idx ? .bold : .medium))
                                .foregroundColor(selectedPageIndex == idx ? .orange : .secondary)
                        }
                        .onTapGesture { selectedPageIndex = idx }
                    }
                }
                .padding(12)
            }
        }
    }

    private var bookTopToolbar: some View {
        HStack(spacing: 12) {
            Button(action: onClose) {
                Label(L("Close Book Studio"), systemImage: "xmark").font(.system(size: 12, weight: .semibold))
            }.buttonStyle(.bordered).controlSize(.small)

            Divider().frame(height: 16)

            Picker(L("Mode"), selection: $defaultLayoutMode) {
                Text(L("Photo Book (Editorial)")).tag(0)
                Text(L("Contact Sheet (3×4)")).tag(1)
                Text(L("Contact Sheet (4×5)")).tag(2)
            }
            .pickerStyle(.segmented)
            .frame(width: 340)
            .onChange(of: defaultLayoutMode) { _, newVal in
                if newVal == 1 || newVal == 2 {
                    pageFormat = .a4Portrait
                    paperTheme = .galleryWhite
                    showFilenames = true
                } else {
                    pageFormat = .landscapeBook
                }
                rebuildPages()
            }

            Spacer()

            Button(action: exportPrintReadyPDF) {
                Label(L("Export Print PDF (300 DPI)"), systemImage: "printer.fill")
                    .font(.system(size: 12, weight: .semibold))
            }
            .buttonStyle(.borderedProminent)
            .tint(.orange)
            .controlSize(.small)
            .disabled(pages.isEmpty)
        }
        .padding(.horizontal, 14).padding(.vertical, 8)
        .background(Color(red: 0.15, green: 0.16, blue: 0.18))
        .overlay(Rectangle().fill(Color.black.opacity(0.6)).frame(height: 1), alignment: .bottom)
    }

    private var centerPageCanvas: some View {
        GeometryReader { geo in
            let ptSize = pageFormat.pointSize
            let aspect = ptSize.width / ptSize.height
            let maxW = max(220, geo.size.width - 72)
            let maxH = max(220, geo.size.height - 96)
            let fitW = min(maxW, maxH * aspect)
            let fitH = fitW / aspect

            VStack(spacing: 12) {
                Spacer()
                if pages.indices.contains(selectedPageIndex) {
                    BookPagePreviewRenderer(
                        store: store, page: pages[selectedPageIndex], pageIndex: selectedPageIndex, totalPages: pages.count,
                        format: pageFormat, theme: paperTheme, margin: marginPt,
                        bookTitle: bookTitle, bookSubtitle: bookSubtitle,
                        showFilenames: showFilenames, showPageNumbers: showPageNumbers,
                        cropToFill: cropToFillSlots, thumbCache: thumbCache, assetLookup: assetLookup,
                        isThumbnail: false
                    )
                    .frame(width: fitW, height: fitH)
                    .cornerRadius(3)
                    .shadow(color: .black.opacity(0.75), radius: 28, y: 12)
                }
                HStack(spacing: 14) {
                    Button(action: { if selectedPageIndex > 0 { selectedPageIndex -= 1 } }) {
                        Image(systemName: "chevron.left")
                    }.disabled(selectedPageIndex <= 0).controlSize(.small)

                    Text(String(format: L("Page %d of %d  •  %@"), selectedPageIndex + 1, max(1, pages.count), L(pageFormat.rawValue)))
                        .font(.system(size: 11, weight: .medium))
                        .foregroundColor(.secondary)

                    Button(action: { if selectedPageIndex + 1 < pages.count { selectedPageIndex += 1 } }) {
                        Image(systemName: "chevron.right")
                    }.disabled(selectedPageIndex + 1 >= pages.count).controlSize(.small)
                }
                Spacer()
            }
            .frame(width: geo.size.width, height: geo.size.height)
        }
    }

    private var rightPageInspector: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 14) {
                Text(L("BOOK & FORMAT")).font(.system(size: 10, weight: .bold)).foregroundColor(.secondary)

                TextField(L("Book Title"), text: $bookTitle).textFieldStyle(.roundedBorder).font(.system(size: 12))
                TextField(L("Subtitle / Date"), text: $bookSubtitle).textFieldStyle(.roundedBorder).font(.system(size: 12))

                Picker(L("Page Size"), selection: $pageFormat) {
                    ForEach(BookPageFormat.allCases) { f in Text(f.rawValue).tag(f) }
                }.font(.system(size: 12))

                Picker(L("Paper Theme"), selection: $paperTheme) {
                    ForEach(BookPaperTheme.allCases) { t in Text(t.rawValue).tag(t) }
                }.font(.system(size: 12))

                VStack(alignment: .leading, spacing: 4) {
                    HStack {
                        Text(L("Margin")).font(.system(size: 11))
                        Spacer()
                        Text("\(Int(marginPt)) pt").font(.system(size: 11)).foregroundColor(.secondary)
                    }
                    Slider(value: $marginPt, in: 12...72, step: 4)
                }

                Toggle(L("Crop photos to fit slots"), isOn: $cropToFillSlots).font(.system(size: 12))
                Toggle(L("Show filename & EXIF below photo"), isOn: $showFilenames).font(.system(size: 12))
                Toggle(L("Show page numbers"), isOn: $showPageNumbers).font(.system(size: 12))

                if pages.indices.contains(selectedPageIndex) {
                    Divider()
                    Text(String(format: L("CURRENT PAGE (%d)"), selectedPageIndex + 1)).font(.system(size: 10, weight: .bold)).foregroundColor(.secondary)

                    Picker(L("Page Layout"), selection: $pages[selectedPageIndex].template) {
                        ForEach(BookPageTemplate.allCases) { tpl in Text(tpl.rawValue).tag(tpl) }
                    }.font(.system(size: 12))

                    TextField(L("Page caption (optional)"), text: $pages[selectedPageIndex].caption)
                        .textFieldStyle(.roundedBorder).font(.system(size: 12))

                    HStack(spacing: 8) {
                        Button(L("Move Up")) {
                            guard selectedPageIndex > 0 else { return }
                            pages.swapAt(selectedPageIndex, selectedPageIndex - 1)
                            selectedPageIndex -= 1
                        }.controlSize(.small).disabled(selectedPageIndex <= 0)

                        Button(L("Move Down")) {
                            guard selectedPageIndex + 1 < pages.count else { return }
                            pages.swapAt(selectedPageIndex, selectedPageIndex + 1)
                            selectedPageIndex += 1
                        }.controlSize(.small).disabled(selectedPageIndex + 1 >= pages.count)

                        Spacer()

                        Button(L("Delete Page"), role: .destructive) {
                            guard pages.count > 1 else { return }
                            pages.remove(at: selectedPageIndex)
                            selectedPageIndex = min(selectedPageIndex, pages.count - 1)
                        }.controlSize(.small).disabled(pages.count <= 1)
                    }
                }
            }
            .padding(14)
        }
    }

    private func rebuildPages() {
        let ids = assets.map(\.localIdentifier)
        guard !ids.isEmpty else {
            pages = [BookPageModel(template: .cover, assetIDs: [])]
            return
        }
        var built: [BookPageModel] = []
        if defaultLayoutMode == 1 {
            var idx = 0
            while idx < ids.count {
                let slice = Array(ids[idx..<min(ids.count, idx + 12)])
                built.append(BookPageModel(template: .contact3x4, assetIDs: slice))
                idx += 12
            }
        } else if defaultLayoutMode == 2 {
            var idx = 0
            while idx < ids.count {
                let slice = Array(ids[idx..<min(ids.count, idx + 20)])
                built.append(BookPageModel(template: .contact4x5, assetIDs: slice))
                idx += 20
            }
        } else {
            built.append(BookPageModel(template: .cover, assetIDs: [ids[0]]))
            var idx = 1
            let cycle: [BookPageTemplate] = [.twoUp, .threeUpEditorial, .oneUp, .fourUp, .fullBleed]
            var cIdx = 0
            while idx < ids.count {
                let tpl = cycle[cIdx % cycle.count]
                let take = min(tpl.slotCount, ids.count - idx)
                let slice = Array(ids[idx..<(idx + take)])
                built.append(BookPageModel(template: tpl, assetIDs: slice))
                idx += take
                cIdx += 1
            }
        }
        pages = built
        selectedPageIndex = 0
    }

    private func addBlankPage() {
        let tpl: BookPageTemplate = defaultLayoutMode == 1 ? .contact3x4 : (defaultLayoutMode == 2 ? .contact4x5 : .twoUp)
        pages.append(BookPageModel(template: tpl, assetIDs: []))
        selectedPageIndex = pages.count - 1
    }

    private func preloadThumbnails() {
        let opts = PHImageRequestOptions()
        opts.deliveryMode = .highQualityFormat
        opts.resizeMode = .fast
        for asset in assets.prefix(120) {
            PHImageManager.default().requestImage(for: asset, targetSize: CGSize(width: 900, height: 900), contentMode: .aspectFit, options: opts) { img, _ in
                if let img = img {
                    DispatchQueue.main.async { self.thumbCache[asset.localIdentifier] = img }
                }
            }
        }
    }

    private func exportPrintReadyPDF() {
        let panel = NSSavePanel()
        panel.allowedContentTypes = [.pdf]
        let clean = bookTitle.replacingOccurrences(of: "/", with: "-")
        panel.nameFieldStringValue = "\(clean.isEmpty ? "PhotoComandor_Photo_Book" : clean).pdf"
        guard panel.runModal() == .OK, let outURL = panel.url else { return }

        isExportingPDF = true
        exportProgress = 0.02

        let snapPages = pages
        let snapFormat = pageFormat
        let snapTheme = paperTheme
        let snapMargin = CGFloat(marginPt)
        let snapTitle = bookTitle
        let snapSub = bookSubtitle
        let snapShowNames = showFilenames
        let snapShowNums = showPageNumbers
        let snapCrop = cropToFillSlots
        let snapLookup = assetLookup

        Task {
            let ok = await BookPDFExporter.exportPDF(
                store: store, pages: snapPages, format: snapFormat, theme: snapTheme,
                margin: snapMargin, bookTitle: snapTitle, bookSubtitle: snapSub,
                showFilenames: snapShowNames, showPageNumbers: snapShowNums,
                cropToFill: snapCrop, assetLookup: snapLookup, outputURL: outURL
            ) { prog in
                Task { @MainActor in self.exportProgress = prog }
            }
            await MainActor.run {
                self.isExportingPDF = false
                if ok { NSWorkspace.shared.activateFileViewerSelecting([outURL]) }
            }
        }
    }
}

private struct BookPagePreviewRenderer: View {
    @ObservedObject var store: LibraryStore
    let page: BookPageModel
    let pageIndex: Int
    let totalPages: Int
    let format: BookPageFormat
    let theme: BookPaperTheme
    let margin: Double
    let bookTitle: String
    let bookSubtitle: String
    let showFilenames: Bool
    let showPageNumbers: Bool
    let cropToFill: Bool
    let thumbCache: [String: NSImage]
    let assetLookup: [String: PHAsset]
    let isThumbnail: Bool

    var body: some View {
        GeometryReader { geo in
            let pt = format.pointSize
            let scale = geo.size.width / max(1, pt.width)
            let rects = page.template.slotRects(in: pt, margin: CGFloat(margin))
            let fgColor = Color(nsColor: theme.textColor)
            let secColor = Color(nsColor: theme.secondaryTextColor)

            ZStack(alignment: .topLeading) {
                Color(nsColor: theme.bgColor)

                ForEach(0..<rects.count, id: \.self) { idx in
                    let r = rects[idx]
                    let assetID = idx < page.assetIDs.count ? page.assetIDs[idx] : nil
                    let captionH: CGFloat = (showFilenames && page.template != .cover && page.template != .fullBleed) ? 14 : 0
                    let imgRect = CGRect(x: r.minX, y: pt.height - r.maxY, width: r.width, height: max(12, r.height - captionH))

                    if let id = assetID, let img = thumbCache[id] {
                        Image(nsImage: img)
                            .resizable()
                            .aspectRatio(contentMode: cropToFill || page.template == .fullBleed ? .fill : .fit)
                            .frame(width: imgRect.width * scale, height: imgRect.height * scale)
                            .clipped()
                            .position(x: imgRect.midX * scale, y: imgRect.midY * scale)
                    } else {
                        Rectangle()
                            .fill(fgColor.opacity(0.06))
                            .overlay(Rectangle().stroke(fgColor.opacity(0.14), style: StrokeStyle(lineWidth: 0.7, dash: [3])))
                            .frame(width: imgRect.width * scale, height: imgRect.height * scale)
                            .position(x: imgRect.midX * scale, y: imgRect.midY * scale)
                    }

                    if !isThumbnail && captionH > 0, let id = assetID, let asset = assetLookup[id] {
                        Text(store.customDisplayName(for: asset))
                            .font(.system(size: max(6, 7.5 * scale), weight: .medium))
                            .foregroundColor(secColor)
                            .lineLimit(1)
                            .frame(width: imgRect.width * scale, alignment: .leading)
                            .position(x: imgRect.midX * scale, y: (imgRect.maxY + 7) * scale)
                    }
                }

                if page.template == .cover {
                    VStack(spacing: 3 * scale) {
                        Text(bookTitle)
                            .font(.system(size: max(8, 24 * scale), weight: .bold, design: .serif))
                            .foregroundColor(fgColor)
                            .lineLimit(1)
                        if !bookSubtitle.isEmpty {
                            Text(bookSubtitle.uppercased())
                                .font(.system(size: max(6, 10 * scale), weight: .semibold))
                                .tracking(1.4 * scale)
                                .foregroundColor(secColor)
                                .lineLimit(1)
                        }
                    }
                    .frame(width: geo.size.width * 0.84)
                    .position(x: geo.size.width * 0.5, y: geo.size.height * 0.86)
                } else if !isThumbnail && !page.caption.isEmpty && page.template != .fullBleed {
                    Text(page.caption)
                        .font(.system(size: max(7, 10 * scale), design: .serif))
                        .foregroundColor(fgColor)
                        .lineLimit(1)
                        .position(x: geo.size.width * 0.5, y: geo.size.height - max(10, 18 * scale))
                }

                if !isThumbnail && showPageNumbers && page.template != .cover && page.template != .fullBleed {
                    Text("\(pageIndex + 1)")
                        .font(.system(size: max(7, 9 * scale), design: .monospaced))
                        .foregroundColor(secColor)
                        .position(x: geo.size.width - CGFloat(margin) * scale, y: geo.size.height - max(10, 16 * scale))
                }
            }
        }
    }
}

enum BookPDFExporter {
    @MainActor
    static func exportPDF(
        store: LibraryStore,
        pages: [BookPageModel],
        format: BookPageFormat,
        theme: BookPaperTheme,
        margin: CGFloat,
        bookTitle: String,
        bookSubtitle: String,
        showFilenames: Bool,
        showPageNumbers: Bool,
        cropToFill: Bool,
        assetLookup: [String: PHAsset],
        outputURL: URL,
        progress: @escaping (Double) -> Void
    ) async -> Bool {
        let ptSize = format.pointSize
        var mediaBox = CGRect(origin: .zero, size: ptSize)
        guard let consumer = CGDataConsumer(url: outputURL as CFURL),
              let pdfCtx = CGContext(consumer: consumer, mediaBox: &mediaBox, nil) else {
            return false
        }

        let titleFont = NSFont(name: "Georgia-Bold", size: 24) ?? NSFont.boldSystemFont(ofSize: 24)
        let subFont = NSFont.systemFont(ofSize: 10, weight: .semibold)
        let capFont = NSFont(name: "Georgia", size: 10.5) ?? NSFont.systemFont(ofSize: 10.5)
        let metaFont = NSFont.systemFont(ofSize: 7.5, weight: .regular)
        let numFont = NSFont.monospacedDigitSystemFont(ofSize: 8.5, weight: .regular)

        for (pIdx, page) in pages.enumerated() {
            progress(Double(pIdx) / Double(max(1, pages.count)))
            pdfCtx.beginPage(mediaBox: &mediaBox)
            pdfCtx.setFillColor(theme.bgColor.cgColor)
            pdfCtx.fill(mediaBox)

            let rects = page.template.slotRects(in: ptSize, margin: margin)
            for (sIdx, r) in rects.enumerated() {
                guard sIdx < page.assetIDs.count, let asset = assetLookup[page.assetIDs[sIdx]] else { continue }
                let captionH: CGFloat = (showFilenames && page.template != .cover && page.template != .fullBleed) ? 14 : 0
                let slotRect = CGRect(x: r.minX, y: r.minY + captionH, width: r.width, height: max(16, r.height - captionH))

                if let cgImg = await loadHighResEditedCGImage(store: store, asset: asset) {
                    drawCGImage(cgImg, in: pdfCtx, slot: slotRect, cropToFill: cropToFill || page.template == .fullBleed)
                }

                if captionH > 0 {
                    let name = store.customDisplayName(for: asset)
                    drawText(name, in: pdfCtx, rect: CGRect(x: r.minX, y: r.minY, width: r.width, height: 12), font: metaFont, color: theme.secondaryTextColor, align: .left)
                }
            }

            if page.template == .cover {
                drawText(bookTitle, in: pdfCtx, rect: CGRect(x: margin, y: ptSize.height * 0.11, width: ptSize.width - margin * 2, height: 32), font: titleFont, color: theme.textColor, align: .center)
                if !bookSubtitle.isEmpty {
                    drawText(bookSubtitle.uppercased(), in: pdfCtx, rect: CGRect(x: margin, y: ptSize.height * 0.075, width: ptSize.width - margin * 2, height: 18), font: subFont, color: theme.secondaryTextColor, align: .center)
                }
            } else if !page.caption.isEmpty && page.template != .fullBleed {
                drawText(page.caption, in: pdfCtx, rect: CGRect(x: margin, y: max(10, margin * 0.35), width: ptSize.width - margin * 2, height: 16), font: capFont, color: theme.textColor, align: .center)
            }

            if showPageNumbers && page.template != .cover && page.template != .fullBleed {
                drawText("\(pIdx + 1)", in: pdfCtx, rect: CGRect(x: ptSize.width - margin - 40, y: max(10, margin * 0.35), width: 40, height: 14), font: numFont, color: theme.secondaryTextColor, align: .right)
            }

            pdfCtx.endPage()
        }

        pdfCtx.closePDF()
        progress(1.0)
        return true
    }

    @MainActor
    private static func loadHighResEditedCGImage(store: LibraryStore, asset: PHAsset) async -> CGImage? {
        let recipe = (asset.localIdentifier == store.selectedAsset?.localIdentifier) ? store.recipe : (store.loadSidecar(for: asset.localIdentifier) ?? EditRecipe())
        return await withCheckedContinuation { cont in
            let opts = PHImageRequestOptions()
            opts.deliveryMode = .highQualityFormat
            opts.isNetworkAccessAllowed = true
            opts.resizeMode = .exact
            PHImageManager.default().requestImage(for: asset, targetSize: CGSize(width: 2400, height: 2400), contentMode: .aspectFit, options: opts) { img, _ in
                guard let img = img else { cont.resume(returning: nil); return }
                var _r = CGRect(origin: .zero, size: img.size)
                if recipe != EditRecipe(), let _cg = img.cgImage(forProposedRect: &_r, context: nil, hints: nil) {
                    let ci = CIImage(cgImage: _cg)
                    let (mergedRec, _) = store.mergedRecipeWithGcLight(recipe)
                    let filtered = store.applyGcLensCorrection(to: store.applyFilters(to: ci, recipe: mergedRec, masterURL: nil), recipe: recipe, exifLens: "", settingsText: "")
                    let ext = filtered.extent
                    if ext.width.isFinite && ext.height.isFinite && !ext.isEmpty,
                       let cg = store.ciContext.createCGImage(filtered, from: ext) {
                        cont.resume(returning: cg)
                        return
                    }
                }
                var r = CGRect(origin: .zero, size: img.size)
                cont.resume(returning: img.cgImage(forProposedRect: &r, context: nil, hints: nil))
            }
        }
    }

    private static func drawCGImage(_ cg: CGImage, in ctx: CGContext, slot: CGRect, cropToFill: Bool) {
        let iw = CGFloat(cg.width), ih = CGFloat(cg.height)
        guard iw > 0, ih > 0, slot.width > 0, slot.height > 0 else { return }
        ctx.saveGState()
        ctx.clip(to: slot)
        let sx = slot.width / iw, sy = slot.height / ih
        let scale = cropToFill ? max(sx, sy) : min(sx, sy)
        let dw = iw * scale, dh = ih * scale
        ctx.draw(cg, in: CGRect(x: slot.midX - dw * 0.5, y: slot.midY - dh * 0.5, width: dw, height: dh))
        ctx.restoreGState()
    }

    private static func drawText(_ text: String, in ctx: CGContext, rect: CGRect, font: NSFont, color: NSColor, align: NSTextAlignment) {
        let para = NSMutableParagraphStyle()
        para.alignment = align
        para.lineBreakMode = .byTruncatingTail
        let attrs: [NSAttributedString.Key: Any] = [.font: font, .foregroundColor: color, .paragraphStyle: para]
        NSGraphicsContext.saveGraphicsState()
        NSGraphicsContext.current = NSGraphicsContext(cgContext: ctx, flipped: false)
        (text as NSString).draw(in: rect, withAttributes: attrs)
        NSGraphicsContext.restoreGraphicsState()
    }
}
