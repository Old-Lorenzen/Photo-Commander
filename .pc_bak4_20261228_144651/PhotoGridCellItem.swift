import SwiftUI
import AppKit
import Photos
import ImageIO
import UniformTypeIdentifiers

@MainActor
final class PhotoGridCellItem: NSCollectionViewItem {
    static let reuseID = NSUserInterfaceItemIdentifier("PhotoGridCellItem")

    private let cardView = NSView()
    private let thumbView = NSImageView()
    private let badgeStack = NSStackView()
    private let ratingLabel = NSTextField(labelWithString: "")
    private let heartView = NSImageView()
    private let rejectView = NSImageView()
    private let checkView = NSImageView()
    private let stackPill = NSTextField(labelWithString: "")
    private let videoPill = NSTextField(labelWithString: "")

    private(set) var currentAssetID: String = ""
    private var requestID: PHImageRequestID = PHInvalidImageRequestID
    private var isLoadingDisk: Bool = false
    private var refreshObserver: NSObjectProtocol?

    override func loadView() {
        let root = NSView(frame: NSRect(x: 0, y: 0, width: 150, height: 150))
        root.wantsLayer = true

        cardView.wantsLayer = true
        cardView.layer?.cornerRadius = 8
        cardView.layer?.borderWidth = 0
        cardView.layer?.borderColor = NSColor.clear.cgColor
        cardView.layer?.backgroundColor = NSColor.clear.cgColor
        cardView.translatesAutoresizingMaskIntoConstraints = false
        root.addSubview(cardView)

        thumbView.imageScaling = .scaleProportionallyUpOrDown
        thumbView.imageAlignment = .alignCenter
        thumbView.wantsLayer = true
        thumbView.layer?.cornerRadius = 5
        thumbView.layer?.masksToBounds = true
        thumbView.translatesAutoresizingMaskIntoConstraints = false
        cardView.addSubview(thumbView)

        badgeStack.orientation = .horizontal
        badgeStack.spacing = 4
        badgeStack.alignment = .centerY
        badgeStack.translatesAutoresizingMaskIntoConstraints = false
        cardView.addSubview(badgeStack)

        for (lbl, bg, fg) in [(stackPill, NSColor.systemOrange, NSColor.black), (ratingLabel, NSColor.black.withAlphaComponent(0.68), NSColor.systemOrange), (videoPill, NSColor.black.withAlphaComponent(0.68), NSColor.white)] {
            lbl.font = .monospacedDigitSystemFont(ofSize: 9.5, weight: .bold)
            lbl.textColor = fg
            lbl.wantsLayer = true
            lbl.layer?.backgroundColor = bg.cgColor
            lbl.layer?.cornerRadius = 4
            lbl.isHidden = true
        }
        ratingLabel.translatesAutoresizingMaskIntoConstraints = false
        videoPill.translatesAutoresizingMaskIntoConstraints = false
        cardView.addSubview(ratingLabel)
        cardView.addSubview(videoPill)

        for (iv, sym, tint) in [(heartView, "heart.fill", NSColor.systemRed), (rejectView, "xmark.circle.fill", NSColor.systemRed), (checkView, "checkmark.circle.fill", NSColor.controlAccentColor)] {
            iv.image = NSImage(systemSymbolName: sym, accessibilityDescription: nil)
            iv.contentTintColor = tint
            iv.isHidden = true
        }
        [stackPill, heartView, rejectView, checkView].forEach { badgeStack.addArrangedSubview($0) }

        NSLayoutConstraint.activate([
            cardView.topAnchor.constraint(equalTo: root.topAnchor), cardView.leadingAnchor.constraint(equalTo: root.leadingAnchor),
            cardView.trailingAnchor.constraint(equalTo: root.trailingAnchor), cardView.bottomAnchor.constraint(equalTo: root.bottomAnchor),
            thumbView.topAnchor.constraint(equalTo: cardView.topAnchor), thumbView.leadingAnchor.constraint(equalTo: cardView.leadingAnchor),
            thumbView.trailingAnchor.constraint(equalTo: cardView.trailingAnchor), thumbView.bottomAnchor.constraint(equalTo: cardView.bottomAnchor),
            badgeStack.topAnchor.constraint(equalTo: cardView.topAnchor, constant: 7), badgeStack.trailingAnchor.constraint(equalTo: cardView.trailingAnchor, constant: -7),
            ratingLabel.bottomAnchor.constraint(equalTo: cardView.bottomAnchor, constant: -7), ratingLabel.leadingAnchor.constraint(equalTo: cardView.leadingAnchor, constant: 7),
            videoPill.bottomAnchor.constraint(equalTo: cardView.bottomAnchor, constant: -7), videoPill.trailingAnchor.constraint(equalTo: cardView.trailingAnchor, constant: -7)
        ])
        self.view = root
        refreshObserver = NotificationCenter.default.addObserver(forName: NSNotification.Name("RefreshAssetThumb"), object: nil, queue: .main) { [weak self] note in
            guard let self, let id = note.object as? String, id == self.currentAssetID else { return }
            if let edited = LibraryStore.shared?.editedThumbnails[id] ?? GridThumbCache.shared.object(forKey: id as NSString) {
                self.thumbView.image = edited
                self.thumbView.needsDisplay = true
            } else {
                self.thumbView.image = nil
                self.isLoadingDisk = false
                self.thumbView.needsDisplay = true
            }
        }
    }

    deinit { if let obs = refreshObserver { NotificationCenter.default.removeObserver(obs) } }

    override func prepareForReuse() {
        super.prepareForReuse()
        if requestID != PHInvalidImageRequestID { PHImageManager.default().cancelImageRequest(requestID); requestID = PHInvalidImageRequestID }
        thumbView.image = nil; currentAssetID = ""; isLoadingDisk = false
        stackPill.isHidden = true; ratingLabel.isHidden = true; ratingLabel.stringValue = ""
        videoPill.isHidden = true; videoPill.stringValue = ""
        heartView.isHidden = true; rejectView.isHidden = true; checkView.isHidden = true
    }

    func applySelectionStyle(isSelected: Bool, showMultiCheck: Bool) {
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        cardView.layer?.borderWidth = isSelected ? 2.5 : 0.0
        cardView.layer?.borderColor = (isSelected ? NSColor.controlAccentColor : NSColor.clear).cgColor
        cardView.layer?.backgroundColor = NSColor.clear.cgColor
        CATransaction.commit()
        if checkView.isHidden == showMultiCheck { checkView.isHidden = !showMultiCheck }
    }

    func configure(asset: PHAsset, store: LibraryStore, isSelected: Bool, showMultiCheck: Bool) {
        let id = asset.localIdentifier
        let sameAsset = (currentAssetID == id)
        if !sameAsset {
            if requestID != PHInvalidImageRequestID { PHImageManager.default().cancelImageRequest(requestID); requestID = PHInvalidImageRequestID }
            thumbView.image = nil
            currentAssetID = id
            isLoadingDisk = false
        }
        applySelectionStyle(isSelected: isSelected, showMultiCheck: showMultiCheck)

        let cnt = store.stackForAsset(id)?.memberIDs.count ?? 0
        if cnt > 1 { if stackPill.isHidden || stackPill.stringValue != " \(cnt) " { stackPill.stringValue = " \(cnt) "; stackPill.isHidden = false } } else { stackPill.isHidden = true }
        heartView.isHidden = !store.isAssetFavorite(asset)
        let isCur = (store.selectedAsset?.localIdentifier == id)
        let isRej = isCur ? store.recipe.isRejected : store.rejectedIDsCache.contains(id)
        rejectView.isHidden = !isRej
        let stars = isCur ? store.recipe.rating : (store.assetRatingsCache[id] ?? 0)
        let starText = stars > 0 && !isRej ? " " + String(repeating: "★", count: stars) + " " : ""
        if starText != ratingLabel.stringValue { ratingLabel.stringValue = starText }
        ratingLabel.isHidden = starText.isEmpty
        if asset.mediaType == .video {
            let s = Int(asset.duration), vp = String(format: " %d:%02d ", s / 60, s % 60)
            if videoPill.stringValue != vp { videoPill.stringValue = vp }
            videoPill.isHidden = false
        } else { videoPill.isHidden = true }

        if let edited = store.editedThumbnails[id] { if thumbView.image !== edited { thumbView.image = edited }; return }
        if let cached = GridThumbCache.shared.object(forKey: id as NSString) { if thumbView.image !== cached { thumbView.image = cached }; return }
        if sameAsset && (thumbView.image != nil || requestID != PHInvalidImageRequestID || isLoadingDisk) { return }
        isLoadingDisk = true

        let dURL = GridThumbCache.diskURL(id)
        DispatchQueue.global(qos: .userInitiated).async { [weak self] in
            if let diskImg = NSImage(contentsOf: dURL), max(diskImg.size.width, diskImg.size.height) >= GridThumbCache.minPixels {
                GridThumbCache.shared.setObject(diskImg, forKey: id as NSString)
                DispatchQueue.main.async { guard let self, self.currentAssetID == id else { return }; if let edited = LibraryStore.shared?.editedThumbnails[id] { self.thumbView.image = edited } else { self.thumbView.image = diskImg } }
                return
            }
            DispatchQueue.main.async { [weak self] in
                guard let self, self.currentAssetID == id else { return }
                let opts = PHImageRequestOptions(); opts.deliveryMode = .opportunistic; opts.resizeMode = .fast; opts.isNetworkAccessAllowed = true
                let px = GridThumbCache.requestPixels
                self.requestID = PHImageManager.default().requestImage(for: asset, targetSize: CGSize(width: px, height: px), contentMode: .aspectFit, options: opts) { [weak self] im, info in
                    guard let self, let im, self.currentAssetID == id else { return }
                    if (info?[PHImageResultIsDegradedKey] as? Bool) ?? false { if self.thumbView.image == nil { self.thumbView.image = im }; return }
                    self.isLoadingDisk = false
                    if let edited = LibraryStore.shared?.editedThumbnails[id] { self.thumbView.image = edited } else { GridThumbCache.shared.setObject(im, forKey: id as NSString); self.thumbView.image = im }
                    if !GridThumbCache.hasValidFile(dURL) {
                        DispatchQueue.global(qos: .utility).async {
                            if let cg = im.cgImage(forProposedRect: nil, context: nil, hints: nil), let dest = CGImageDestinationCreateWithURL(dURL as CFURL, UTType.jpeg.identifier as CFString, 1, nil) { CGImageDestinationAddImage(dest, cg, [kCGImageDestinationLossyCompressionQuality: 0.86] as CFDictionary); CGImageDestinationFinalize(dest) }
                        }
                    }
                }
            }
        }
    }
}
