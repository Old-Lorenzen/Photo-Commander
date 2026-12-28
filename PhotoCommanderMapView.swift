import CoreLocation

final class GeolocationCache: @unchecked Sendable {
    static let shared = GeolocationCache()
    private let lock = NSLock()
    private var coordsByID: [String: (lat: Double, lon: Double)] = [:]
    private var placeByBucket: [String: String] = [:]
    private var inFlightBuckets: Set<String> = []
    private var cachedAnnKey: String = ""
    private var cachedAnnotations: [PhotoAnnotation] = []
    private var cachedAllLibraryAnnotations: [PhotoAnnotation]? = nil
    private let coordsURL: URL
    private let placesURL: URL

    private init() {
        let dir = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask).first!.appendingPathComponent("PhotoCommander", isDirectory: true)
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        coordsURL = dir.appendingPathComponent("geo_coords_cache.json")
        placesURL = dir.appendingPathComponent("geo_places_cache.json")
        if let d = try? Data(contentsOf: coordsURL),
           let raw = try? JSONDecoder().decode([String: [Double]].self, from: d) {
            for (k, v) in raw where v.count == 2 { coordsByID[k] = (v[0], v[1]) }
        }
        if let d = try? Data(contentsOf: placesURL),
           let raw = try? JSONDecoder().decode([String: String].self, from: d) {
            placeByBucket = raw
        }
    }

    func invalidate() {
        lock.lock(); cachedAnnKey = ""; cachedAnnotations = []; cachedAllLibraryAnnotations = nil; coordsByID.removeAll(); lock.unlock()
        try? FileManager.default.removeItem(at: coordsURL)
    }

    func allLibraryAnnotations() -> [PhotoAnnotation] {
        lock.lock()
        if let hit = cachedAllLibraryAnnotations { lock.unlock(); return hit }
        lock.unlock()
        var all: [PHAsset] = []
        let fetch = PHAsset.fetchAssets(with: nil)
        all.reserveCapacity(fetch.count)
        fetch.enumerateObjects { asset, _, _ in
            if asset.location != nil { all.append(asset) }
        }
        let res = annotations(for: all)
        lock.lock()
        cachedAllLibraryAnnotations = res
        lock.unlock()
        return res
    }

    func annotations(for assets: [PHAsset]) -> [PhotoAnnotation] {
        let key = "\(assets.count)|\(assets.first?.localIdentifier ?? "")|\(assets.last?.localIdentifier ?? "")"
        lock.lock()
        if key == cachedAnnKey && !cachedAnnotations.isEmpty {
            let hit = cachedAnnotations
            lock.unlock()
            return hit
        }
        lock.unlock()
        var result: [PhotoAnnotation] = []
        result.reserveCapacity(assets.count / 2)
        var dirty = false
        lock.lock()
        for asset in assets {
            let id = asset.localIdentifier
            if let c = coordsByID[id] {
                result.append(PhotoAnnotation(asset: asset, coordinate: CLLocationCoordinate2D(latitude: c.lat, longitude: c.lon)))
            } else if let loc = asset.location,
                      CLLocationCoordinate2DIsValid(loc.coordinate),
                      !(abs(loc.coordinate.latitude) < 0.0001 && abs(loc.coordinate.longitude) < 0.0001) {
                let lat = loc.coordinate.latitude, lon = loc.coordinate.longitude
                coordsByID[id] = (lat, lon)
                dirty = true
                result.append(PhotoAnnotation(asset: asset, coordinate: loc.coordinate))
            }
        }
        cachedAnnKey = key
        cachedAnnotations = result
        let snapshot = dirty ? coordsByID : nil
        lock.unlock()
        if let snapshot {
            let url = coordsURL
            DispatchQueue.global(qos: .utility).async {
                let enc = snapshot.mapValues { [$0.lat, $0.lon] }
                if let data = try? JSONEncoder().encode(enc) { try? data.write(to: url, options: .atomic) }
            }
        }
        return result
    }

    func placeName(for coord: CLLocationCoordinate2D, completion: (@Sendable (String) -> Void)? = nil) -> String? {
        let key = String(format: "%.2f,%.2f", coord.latitude, coord.longitude)
        lock.lock()
        if let hit = placeByBucket[key] { lock.unlock(); return hit }
        if inFlightBuckets.contains(key) { lock.unlock(); return nil }
        inFlightBuckets.insert(key)
        lock.unlock()

        CLGeocoder().reverseGeocodeLocation(CLLocation(latitude: coord.latitude, longitude: coord.longitude)) { placemarks, _ in
            let pm = placemarks?.first
            let parts = [pm?.locality ?? pm?.subAdministrativeArea, pm?.country].compactMap { $0 }
            let label = parts.isEmpty ? nil : parts.joined(separator: ", ")
            self.lock.lock()
            self.inFlightBuckets.remove(key)
            if let label { self.placeByBucket[key] = label }
            let snap = self.placeByBucket
            self.lock.unlock()
            if let label {
                let url = self.placesURL
                DispatchQueue.global(qos: .utility).async {
                    if let data = try? JSONEncoder().encode(snap) { try? data.write(to: url, options: .atomic) }
                }
                if let completion { DispatchQueue.main.async { completion(label) } }
            }
        }
        return nil
    }
}

import SwiftUI
import MapKit
import Photos

final class PhotoAnnotation: NSObject, MKAnnotation {
    let asset: PHAsset
    dynamic var coordinate: CLLocationCoordinate2D
    var title: String?
    var subtitle: String?
    init(asset: PHAsset, coordinate: CLLocationCoordinate2D) {
        self.asset = asset
        self.coordinate = coordinate
    }
    func populateMetadataIfNeeded() {
        if title == nil {
            // The pin's callout drew the raw filename; show the date instead and no subtitle.
            title = asset.creationDate?.formatted(date: .abbreviated, time: .shortened) ?? ""
            subtitle = nil
        }
    }
}

final class MapBucketCluster: NSObject, MKAnnotation {
    dynamic var coordinate: CLLocationCoordinate2D
    let count: Int
    let representative: PhotoAnnotation
    init(coordinate: CLLocationCoordinate2D, count: Int, representative: PhotoAnnotation) {
        self.coordinate = coordinate
        self.count = count
        self.representative = representative
    }
}

struct ClusteredMapView: NSViewRepresentable {
    let annotations: [PhotoAnnotation]
    let mapStyleIndex: Int
    let showTripRoute: Bool
    let searchRegion: MKCoordinateRegion?
    let searchTrigger: Int
    let centerCoordOut: Binding<CLLocationCoordinate2D>
    let visibleAssetsOut: Binding<[PHAsset]>
    let focusCoord: CLLocationCoordinate2D?
    let focusTrigger: Int
    var onSelect: (PHAsset) -> Void
    var onDoubleClick: (PHAsset) -> Void
    var onDropGPS: ((CLLocationCoordinate2D) -> Void)? = nil

    func makeCoordinator() -> Coordinator { Coordinator(self) }

    func makeNSView(context: Context) -> MKMapView {
        let map = MKMapView()
        map.delegate = context.coordinator
        map.mapType = .hybrid
        map.showsZoomControls = true
        map.showsCompass = true
        map.showsScale = true
        let dbl = NSClickGestureRecognizer(target: context.coordinator, action: #selector(Coordinator.handleDoubleClick(_:)))
        dbl.numberOfClicksRequired = 2
        dbl.delaysPrimaryMouseButtonEvents = false
        map.addGestureRecognizer(dbl)
        let optClick = NSClickGestureRecognizer(target: context.coordinator, action: #selector(Coordinator.handleOptionClick(_:)))
        optClick.buttonMask = 0x1
        optClick.delaysPrimaryMouseButtonEvents = false
        optClick.delegate = context.coordinator
        map.addGestureRecognizer(optClick)
        return map
    }

    func updateNSView(_ map: MKMapView, context: Context) {
        context.coordinator.parent = self
        if context.coordinator.lastStyleIndex != mapStyleIndex {
            context.coordinator.lastStyleIndex = mapStyleIndex
            if mapStyleIndex == 0 {
                map.preferredConfiguration = MKStandardMapConfiguration(elevationStyle: .flat, emphasisStyle: .default)
                map.mapType = .standard
            } else if mapStyleIndex == 1 {
                map.preferredConfiguration = MKHybridMapConfiguration(elevationStyle: .flat)
                map.mapType = .hybrid
            } else {
                map.preferredConfiguration = MKImageryMapConfiguration(elevationStyle: .flat)
                map.mapType = .satellite
            }
        }

        let firstID = annotations.first?.asset.localIdentifier
        let lastID = annotations.last?.asset.localIdentifier
        if context.coordinator.allAnnotations.count != annotations.count ||
            context.coordinator.lastFirstID != firstID ||
            context.coordinator.lastLastID != lastID {
            let isInitialLoad = !context.coordinator.didSetInitialRegion
            context.coordinator.allAnnotations = annotations
            context.coordinator.lastFirstID = firstID
            context.coordinator.lastLastID = lastID
            if isInitialLoad {
                if let fc = focusCoord {
                    context.coordinator.didSetInitialRegion = true
                    map.setRegion(MKCoordinateRegion(center: fc, span: MKCoordinateSpan(latitudeDelta: 0.02, longitudeDelta: 0.02)), animated: false)
                } else if !annotations.isEmpty {
                    context.coordinator.didSetInitialRegion = true
                    let lats = annotations.map { $0.coordinate.latitude }, lons = annotations.map { $0.coordinate.longitude }
                    if let minLat = lats.min(), let maxLat = lats.max(), let minLon = lons.min(), let maxLon = lons.max() {
                        let center = CLLocationCoordinate2D(latitude: (minLat + maxLat) * 0.5, longitude: (minLon + maxLon) * 0.5)
                        let span = MKCoordinateSpan(latitudeDelta: max(0.05, (maxLat - minLat) * 1.35), longitudeDelta: max(0.05, (maxLon - minLon) * 1.35))
                        map.setRegion(MKCoordinateRegion(center: center, span: span), animated: false)
                    }
                }
            }
            context.coordinator.refreshVisibleClusters(in: map)
        }
        if context.coordinator.lastFocusTrigger != focusTrigger, let fc = focusCoord {
            context.coordinator.lastFocusTrigger = focusTrigger
            map.setRegion(MKCoordinateRegion(center: fc, span: MKCoordinateSpan(latitudeDelta: 0.015, longitudeDelta: 0.015)), animated: true)
        }
        if context.coordinator.lastSearchTrigger != searchTrigger, let sr = searchRegion {
            context.coordinator.lastSearchTrigger = searchTrigger
            map.setRegion(sr, animated: true)
        }
        if context.coordinator.lastShowRoute != showTripRoute {
            context.coordinator.lastShowRoute = showTripRoute
            context.coordinator.refreshVisibleClusters(in: map)
        }
    }

    final class Coordinator: NSObject, MKMapViewDelegate, NSGestureRecognizerDelegate {
        var parent: ClusteredMapView
        var allAnnotations: [PhotoAnnotation] = []
        weak var selectedAnnotation: PhotoAnnotation?
        var lastFocusTrigger: Int = 0
        var lastSearchTrigger: Int = 0
        var lastShowRoute: Bool = false
        var lastStyleIndex: Int = -1
        var lastFirstID: String? = nil
        var lastLastID: String? = nil
        var didSetInitialRegion: Bool = false

        func gestureRecognizerShouldBegin(_ gestureRecognizer: NSGestureRecognizer) -> Bool {
            return NSEvent.modifierFlags.contains(.option)
        }
        private var debounceWork: DispatchWorkItem?
        init(_ parent: ClusteredMapView) { self.parent = parent }

        func mapView(_ mapView: MKMapView, regionDidChangeAnimated animated: Bool) {
            debounceWork?.cancel()
            let item = DispatchWorkItem { [weak self, weak mapView] in
                guard let self, let mapView else { return }
                self.refreshVisibleClusters(in: mapView)
            }
            debounceWork = item
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.12, execute: item)
        }

        func refreshVisibleClusters(in mapView: MKMapView) {
            let reg = mapView.region
            let latSpan = max(0.0005, reg.span.latitudeDelta)
            let lonSpan = max(0.0005, reg.span.longitudeDelta)
            let minLat = reg.center.latitude - latSpan * 0.75
            let maxLat = reg.center.latitude + latSpan * 0.75
            let minLon = reg.center.longitude - lonSpan * 0.75
            let maxLon = reg.center.longitude + lonSpan * 0.75

            let cellLat = latSpan / 10.0
            let cellLon = lonSpan / 12.0
            var buckets: [Int: (sumLat: Double, sumLon: Double, count: Int, rep: PhotoAnnotation)] = [:]
            buckets.reserveCapacity(140)

            for ann in allAnnotations {
                let lat = ann.coordinate.latitude, lon = ann.coordinate.longitude
                if lat < minLat || lat > maxLat || lon < minLon || lon > maxLon { continue }
                let gx = Int(floor((lon + 180.0) / cellLon))
                let gy = Int(floor((lat + 90.0) / cellLat))
                let key = (gx &* 73856093) ^ (gy &* 19349663)
                if var b = buckets[key] {
                    b.sumLat += lat; b.sumLon += lon; b.count += 1
                    buckets[key] = b
                } else {
                    buckets[key] = (lat, lon, 1, ann)
                }
            }

            var nextAnns: [MKAnnotation] = []
            nextAnns.reserveCapacity(buckets.count)
            for b in buckets.values {
                if b.count == 1 {
                    nextAnns.append(b.rep)
                } else {
                    let c = CLLocationCoordinate2D(latitude: b.sumLat / Double(b.count), longitude: b.sumLon / Double(b.count))
                    nextAnns.append(MapBucketCluster(coordinate: c, count: b.count, representative: b.rep))
                }
            }
            let oldToRemove = mapView.annotations.filter { !($0 is MKUserLocation) }
            mapView.removeAnnotations(oldToRemove)
            mapView.addAnnotations(nextAnns)
            mapView.removeOverlays(mapView.overlays)
            var vis: [PhotoAnnotation] = []
            for ann in allAnnotations {
                let lat = ann.coordinate.latitude, lon = ann.coordinate.longitude
                if lat >= minLat && lat <= maxLat && lon >= minLon && lon <= maxLon { vis.append(ann) }
            }
            vis.sort { ($0.asset.creationDate ?? .distantPast) < ($1.asset.creationDate ?? .distantPast) }
            if parent.showTripRoute && vis.count >= 2 {
                let coords = vis.prefix(600).map { $0.coordinate }
                mapView.addOverlay(MKPolyline(coordinates: coords, count: coords.count))
            }
            let cc = mapView.centerCoordinate
            let va = vis.map { $0.asset }
            DispatchQueue.main.async {
                self.parent.centerCoordOut.wrappedValue = cc
                self.parent.visibleAssetsOut.wrappedValue = va
            }
        }

        func mapView(_ mapView: MKMapView, rendererFor overlay: MKOverlay) -> MKOverlayRenderer {
            if let poly = overlay as? MKPolyline {
                let r = MKPolylineRenderer(polyline: poly)
                r.strokeColor = NSColor.systemOrange.withAlphaComponent(0.85)
                r.lineWidth = 2.5
                r.lineDashPattern = [6, 4]
                return r
            }
            return MKOverlayRenderer(overlay: overlay)
        }

        func mapView(_ mapView: MKMapView, viewFor annotation: MKAnnotation) -> MKAnnotationView? {
            if let cluster = annotation as? MapBucketCluster {
                let v = mapView.dequeueReusableAnnotationView(withIdentifier: "thumb_pin") as? PhotoThumbnailAnnotationView
                    ?? PhotoThumbnailAnnotationView(annotation: cluster, reuseIdentifier: "thumb_pin")
                v.annotation = cluster
                v.canShowCallout = false
                v.configure(asset: cluster.representative.asset, count: cluster.count)
                return v
            }
            guard let photoAnn = annotation as? PhotoAnnotation else { return nil }
            let v = mapView.dequeueReusableAnnotationView(withIdentifier: "thumb_pin") as? PhotoThumbnailAnnotationView
                ?? PhotoThumbnailAnnotationView(annotation: photoAnn, reuseIdentifier: "thumb_pin")
            v.annotation = photoAnn
            v.canShowCallout = true
            v.configure(asset: photoAnn.asset, count: 1)
            return v
        }

        func mapView(_ mapView: MKMapView, didSelect view: MKAnnotationView) {
            if let cluster = view.annotation as? MapBucketCluster {
                mapView.deselectAnnotation(cluster, animated: false)
                let nextSpan = MKCoordinateSpan(latitudeDelta: max(0.004, mapView.region.span.latitudeDelta * 0.28),
                                                longitudeDelta: max(0.004, mapView.region.span.longitudeDelta * 0.28))
                mapView.setRegion(MKCoordinateRegion(center: cluster.coordinate, span: nextSpan), animated: true)
                return
            }
            guard let photoAnn = view.annotation as? PhotoAnnotation else { return }
            photoAnn.populateMetadataIfNeeded()
            selectedAnnotation = photoAnn
            parent.onSelect(photoAnn.asset)

            let iv = NSImageView(frame: NSRect(x: 0, y: 0, width: 44, height: 44))
            iv.imageScaling = .scaleProportionallyUpOrDown
            iv.wantsLayer = true; iv.layer?.cornerRadius = 5; iv.layer?.masksToBounds = true
            if let cached = GridThumbCache.shared.object(forKey: photoAnn.asset.localIdentifier as NSString) {
                iv.image = cached
            } else {
                let opts = PHImageRequestOptions(); opts.deliveryMode = .opportunistic; opts.resizeMode = .fast
                PHImageManager.default().requestImage(for: photoAnn.asset, targetSize: CGSize(width: 96, height: 96), contentMode: .aspectFill, options: opts) { img, _ in
                    if let img { DispatchQueue.main.async { iv.image = img } }
                }
            }
            view.leftCalloutAccessoryView = iv
            let btn = NSButton(title: "Edit", target: self, action: #selector(handleCalloutEdit))
            btn.bezelStyle = .rounded; btn.controlSize = .small
            view.rightCalloutAccessoryView = btn
        }

        @objc func handleCalloutEdit() {
            if let ann = selectedAnnotation { parent.onDoubleClick(ann.asset) }
        }

        @objc func handleDoubleClick(_ gesture: NSClickGestureRecognizer) {
            if let ann = selectedAnnotation { parent.onDoubleClick(ann.asset) }
        }

        @objc func handleOptionClick(_ gesture: NSClickGestureRecognizer) {
            guard NSEvent.modifierFlags.contains(.option), let map = gesture.view as? MKMapView else { return }
            let coord = map.convert(gesture.location(in: map), toCoordinateFrom: map)
            parent.onDropGPS?(coord)
        }
    }
}


final class PhotoThumbnailAnnotationView: MKAnnotationView {
    private let cardView = NSView()
    private let imageView = NSImageView()
    private let badgeLabel = NSTextField(labelWithString: "")
    private var currentAssetID: String = ""

    override init(annotation: MKAnnotation?, reuseIdentifier: String?) {
        super.init(annotation: annotation, reuseIdentifier: reuseIdentifier)
        frame = NSRect(x: 0, y: 0, width: 56, height: 56)
        centerOffset = NSPoint(x: 0, y: -26)
        wantsLayer = true
        shadow = NSShadow()
        shadow?.shadowColor = NSColor.black.withAlphaComponent(0.45)
        shadow?.shadowOffset = NSSize(width: 0, height: -2)
        shadow?.shadowBlurRadius = 5

        cardView.frame = NSRect(x: 1, y: 1, width: 54, height: 54)
        cardView.wantsLayer = true
        cardView.layer?.backgroundColor = NSColor.white.cgColor
        cardView.layer?.cornerRadius = 9
        cardView.layer?.masksToBounds = true
        addSubview(cardView)

        imageView.frame = NSRect(x: 2.5, y: 2.5, width: 49, height: 49)
        imageView.imageScaling = .scaleProportionallyUpOrDown
        imageView.wantsLayer = true
        imageView.layer?.cornerRadius = 7
        imageView.layer?.masksToBounds = true
        imageView.layer?.backgroundColor = NSColor(white: 0.2, alpha: 1).cgColor
        cardView.addSubview(imageView)

        badgeLabel.font = NSFont.systemFont(ofSize: 10, weight: .bold)
        badgeLabel.textColor = .white
        badgeLabel.alignment = .center
        badgeLabel.wantsLayer = true
        badgeLabel.layer?.backgroundColor = NSColor.black.withAlphaComponent(0.75).cgColor
        badgeLabel.layer?.cornerRadius = 7
        badgeLabel.layer?.masksToBounds = true
        cardView.addSubview(badgeLabel)
    }

    required init?(coder: NSCoder) { fatalError() }

    func configure(asset: PHAsset, count: Int) {
        if count > 1 {
            let txt = count >= 1000 ? String(format: "%.1fk", Double(count) / 1000.0) : "\(count)"
            badgeLabel.stringValue = txt
            let w = max(20, CGFloat(txt.count * 7 + 8))
            badgeLabel.frame = NSRect(x: 51 - w, y: 4, width: w, height: 15)
            badgeLabel.isHidden = false
        } else {
            badgeLabel.isHidden = true
        }
        let aid = asset.localIdentifier
        guard currentAssetID != aid || imageView.image == nil else { return }
        currentAssetID = aid
        let key = aid as NSString
        if let cached = MapPinThumbCache.shared.object(forKey: key) ?? GridThumbCache.shared.object(forKey: key) {
            imageView.image = cached
            return
        }
        imageView.image = nil
        let opts = PHImageRequestOptions()
        opts.deliveryMode = .fastFormat
        opts.resizeMode = .fast
        opts.isNetworkAccessAllowed = false
        PHImageManager.default().requestImage(for: asset, targetSize: CGSize(width: 128, height: 128), contentMode: .aspectFill, options: opts) { [weak self] img, _ in
            guard let self, let img else { return }
            MapPinThumbCache.shared.setObject(img, forKey: key)
            DispatchQueue.main.async {
                if self.currentAssetID == aid { self.imageView.image = img }
            }
        }
    }
}

final class MapPinThumbCache {
    static let shared: NSCache<NSString, NSImage> = {
        let c = NSCache<NSString, NSImage>()
        c.countLimit = 400
        return c
    }()
}

struct ApplePhotosMapPinView: View {
    let asset: PHAsset?
    let count: Int
    @State private var thumb: NSImage? = nil

    var body: some View {
        VStack(spacing: 0) {
            ZStack(alignment: .bottomLeading) {
                RoundedRectangle(cornerRadius: 10, style: .continuous)
                    .fill(Color(nsColor: .windowBackgroundColor))
                if let thumb {
                    Image(nsImage: thumb)
                        .resizable()
                        .aspectRatio(contentMode: .fill)
                        .frame(width: 58, height: 58)
                        .clipShape(RoundedRectangle(cornerRadius: 8, style: .continuous))
                        .padding(3)
                } else {
                    RoundedRectangle(cornerRadius: 8, style: .continuous)
                        .fill(Color.secondary.opacity(0.25))
                        .frame(width: 58, height: 58)
                        .padding(3)
                }
                if count > 1 {
                    Text("\(count)")
                        .font(.system(size: 11, weight: .bold, design: .rounded))
                        .foregroundColor(.white)
                        .padding(.horizontal, 6)
                        .padding(.vertical, 2)
                        .background(Color.black.opacity(0.55), in: Capsule())
                        .padding(6)
                }
            }
            .frame(width: 64, height: 64)
            .background(Color.white, in: RoundedRectangle(cornerRadius: 10, style: .continuous))
            .shadow(color: .black.opacity(0.35), radius: 5, x: 0, y: 2)

            Path { p in
                p.move(to: CGPoint(x: 0, y: 0))
                p.addLine(to: CGPoint(x: 12, y: 0))
                p.addLine(to: CGPoint(x: 6, y: 6))
                p.closeSubpath()
            }
            .fill(Color.white)
            .frame(width: 12, height: 6)
            .shadow(color: .black.opacity(0.2), radius: 2, x: 0, y: 1)
        }
        .onAppear(perform: loadFastThumb)
        .onChange(of: asset?.localIdentifier) { _, _ in
            thumb = nil
            loadFastThumb()
        }
    }

    private func loadFastThumb() {
        guard thumb == nil, let asset else { return }
        let key = asset.localIdentifier as NSString
        if let cached = MapPinThumbCache.shared.object(forKey: key) {
            self.thumb = cached; return
        }
        let opts = PHImageRequestOptions()
        opts.deliveryMode = .fastFormat
        opts.resizeMode = .fast
        opts.isNetworkAccessAllowed = false
        PHImageManager.default().requestImage(for: asset, targetSize: CGSize(width: 128, height: 128), contentMode: .aspectFill, options: opts) { img, _ in
            if let img {
                MapPinThumbCache.shared.setObject(img, forKey: key)
                DispatchQueue.main.async { self.thumb = img }
            }
        }
    }
}

struct PlacesMapView: View {
    @ObservedObject var store: LibraryStore
    var onEditPhoto: (PHAsset) -> Void
    var onShowInGrid: (([PHAsset]) -> Void)? = nil
    @State private var mapStyleIndex: Int = 1
    @State private var scopeMode: Int = 0
    @State private var showTripRoute: Bool = false
    @State private var placeQuery: String = ""
    @State private var searchRegion: MKCoordinateRegion? = nil
    @State private var searchTrigger: Int = 0
    @State private var mapCenterCoord: CLLocationCoordinate2D = CLLocationCoordinate2D(latitude: 25.2048, longitude: 55.2708)
    @State private var visibleAreaAssets: [PHAsset] = []
    @State private var gpsStatusToast: String = ""
    @State private var geoRefreshTick: Int = 0
    @State private var focusTrigger: Int = 0
    @State private var cachedPlaceLabel: String = ""

    var annotations: [PhotoAnnotation] {
        _ = geoRefreshTick
        return scopeMode == 1
            ? GeolocationCache.shared.annotations(for: store.assets)
            : GeolocationCache.shared.allLibraryAnnotations()
    }

    var body: some View {
        ZStack {
            let pins = annotations
            ClusteredMapView(
                annotations: pins,
                mapStyleIndex: mapStyleIndex,
                showTripRoute: showTripRoute,
                searchRegion: searchRegion,
                searchTrigger: searchTrigger,
                centerCoordOut: $mapCenterCoord,
                visibleAssetsOut: $visibleAreaAssets,
                focusCoord: store.selectedAsset?.location?.coordinate,
                focusTrigger: focusTrigger,
                onSelect: { asset in
                    store.selectedAssetIDs = [asset.localIdentifier]
                    store.selectAsset(asset)
                },
                onDoubleClick: { asset in
                    store.selectAsset(asset)
                    onEditPhoto(asset)
                },
                onDropGPS: { coord in assignGPSToSelected(at: coord) }
            )
            if store.selectedAsset != nil {
                Image(systemName: "plus")
                    .font(.system(size: 16, weight: .bold))
                    .foregroundColor(.orange)
                    .shadow(color: .black.opacity(0.85), radius: 2)
                    .allowsHitTesting(false)
            }

            if let sel = store.selectedAsset, sel.location != nil {
                VStack {
                    Spacer()
                    HStack {
                        ApplePhotosMapPinView(asset: sel, count: pins.count).padding(8)
                        Spacer()
                    }
                }
                .allowsHitTesting(false)
            }

            VStack {
                HStack(spacing: 8) {
                    Picker("", selection: $mapStyleIndex) {
                        Text("Standard").tag(0)
                        Text("Hybrid").tag(1)
                        Text("Satellit").tag(2)
                    }
                    .labelsHidden()
                    .pickerStyle(.segmented)
                    .fixedSize()
                    .padding(4)
                    .background(.ultraThinMaterial, in: RoundedRectangle(cornerRadius: 8))

                    Picker("", selection: $scopeMode) {
                        Text("Alle fotos").tag(0)
                        Text("Aktuelt album").tag(1)
                    }
                    .labelsHidden()
                    .pickerStyle(.segmented)
                    .fixedSize()
                    .padding(4)
                    .background(.ultraThinMaterial, in: RoundedRectangle(cornerRadius: 8))

                    HStack(spacing: 4) {
                        Button(action: searchPlaceOnMap) {
                            Image(systemName: "magnifyingglass").font(.caption).foregroundColor(.orange)
                        }.buttonStyle(.plain)
                        TextField("Søg by eller sted...", text: $placeQuery)
                            .textFieldStyle(.plain).font(.caption).frame(width: 145)
                            .onSubmit { searchPlaceOnMap() }
                    }
                    .padding(.horizontal, 8).padding(.vertical, 6)
                    .background(.ultraThinMaterial, in: RoundedRectangle(cornerRadius: 8))

                    Toggle(isOn: $showTripRoute) {
                        Label("Rute", systemImage: "point.topleft.down.curvedto.point.bottomright.up")
                            .font(.caption.bold())
                    }
                    .toggleStyle(.button).tint(.orange).controlSize(.small)

                    if store.selectedAsset != nil || !store.selectedAssetIDs.isEmpty {
                        Button(action: { assignGPSToSelected(at: mapCenterCoord) }) {
                            Label("Add GPS Here", systemImage: "mappin.and.ellipse").font(.caption.bold())
                        }
                        .buttonStyle(.borderedProminent).tint(.orange).controlSize(.small)
                        if store.selectedAsset?.location != nil {
                            Button(action: removeGPSFromSelected) {
                                Label("Remove GPS", systemImage: "mappin.slash").font(.caption.bold())
                            }
                            .buttonStyle(.bordered).tint(.red).controlSize(.small)
                        }
                    }

                    if !visibleAreaAssets.isEmpty, let onShowInGrid {
                        Button(action: { onShowInGrid(visibleAreaAssets) }) {
                            Label("Vis \(visibleAreaAssets.count) i gitter", systemImage: "square.grid.2x2")
                                .font(.caption.bold())
                        }
                        .buttonStyle(.bordered).controlSize(.small)
                    }

                    if store.selectedAsset?.location != nil {
                        Button(action: { focusTrigger += 1 }) {
                            Label("Zoom til valgt", systemImage: "location.fill").font(.caption.bold())
                        }
                        .buttonStyle(.borderedProminent).tint(.orange).controlSize(.small)
                    }
                    Spacer()
                }
                .padding(12)
                Spacer()
                HStack {
                    HStack(spacing: 10) {
                        Label("\(pins.count) geotagged photos", systemImage: "mappin.and.ellipse").font(.caption)
                        if let loc = store.selectedAsset?.location {
                            if !cachedPlaceLabel.isEmpty {
                                Text(cachedPlaceLabel).font(.caption.bold()).foregroundColor(.white)
                            }
                            Text(String(format: "%.5f°, %.5f°", loc.coordinate.latitude, loc.coordinate.longitude))
                                .font(.caption2.monospacedDigit()).foregroundColor(.orange)
                        }
                    }
                    .padding(8).background(.ultraThinMaterial).cornerRadius(8)
                    Spacer()
                }
                .padding(12)
            }
        }
        .onAppear { updatePlaceLabel() }
        .onChange(of: store.selectedAsset?.localIdentifier) { _, _ in updatePlaceLabel() }
        .overlay(alignment: .top) {
            if !gpsStatusToast.isEmpty {
                Text(gpsStatusToast)
                    .font(.caption.bold())
                    .padding(.horizontal, 12).padding(.vertical, 6)
                    .background(.ultraThinMaterial, in: Capsule())
                    .padding(.top, 56)
            }
        }
    }

    private func updatePlaceLabel() {
        guard let c = store.selectedAsset?.location?.coordinate else { cachedPlaceLabel = ""; return }
        if let hit = GeolocationCache.shared.placeName(for: c, completion: { cachedPlaceLabel = $0 }) {
            cachedPlaceLabel = hit
        } else {
            cachedPlaceLabel = ""
        }
    }

    private func searchPlaceOnMap() {
        let q = placeQuery.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !q.isEmpty else { return }
        let req = MKLocalSearch.Request()
        req.naturalLanguageQuery = q
        MKLocalSearch(request: req).start { resp, _ in
            guard let item = resp?.mapItems.first else { return }
            let span = MKCoordinateSpan(latitudeDelta: 0.12, longitudeDelta: 0.12)
            DispatchQueue.main.async {
                self.searchRegion = MKCoordinateRegion(center: item.placemark.coordinate, span: span)
                self.searchTrigger += 1
            }
        }
    }

    private func selectedTargetAssets() -> [PHAsset] {
        let targetIDs = store.selectedAssetIDs.isEmpty
            ? (store.selectedAsset.map { [$0.localIdentifier] } ?? [])
            : Array(store.selectedAssetIDs)
        guard !targetIDs.isEmpty else { return [] }
        let fetch = PHAsset.fetchAssets(withLocalIdentifiers: targetIDs, options: nil)
        var list: [PHAsset] = []
        fetch.enumerateObjects { a, _, _ in list.append(a) }
        return list
    }

    private func refreshSelectedAssetsAfterGPSChange(_ ids: [String]) {
        guard let curID = store.selectedAsset?.localIdentifier, ids.contains(curID) else { return }
        if let updated = PHAsset.fetchAssets(withLocalIdentifiers: [curID], options: nil).firstObject {
            store.selectedAsset = updated
            updatePlaceLabel()
        }
    }

    private func assignGPSToSelected(at coord: CLLocationCoordinate2D) {
        let assetsToTag = selectedTargetAssets()
        guard !assetsToTag.isEmpty else { return }
        let loc = CLLocation(latitude: coord.latitude, longitude: coord.longitude)
        let ids = assetsToTag.map { $0.localIdentifier }
        PHPhotoLibrary.shared().performChanges({
            for asset in assetsToTag { PHAssetChangeRequest(for: asset).location = loc }
        }) { ok, _ in
            DispatchQueue.main.async {
                if ok {
                    GeolocationCache.shared.invalidate()
                    self.geoRefreshTick += 1
                    self.refreshSelectedAssetsAfterGPSChange(ids)
                    self.gpsStatusToast = String(format: "GPS saved on %d photo(s): %.4f°, %.4f°", assetsToTag.count, loc.coordinate.latitude, loc.coordinate.longitude)
                    DispatchQueue.main.asyncAfter(deadline: .now() + 2.8) { self.gpsStatusToast = "" }
                }
            }
        }
    }

    private func removeGPSFromSelected() {
        let assetsToClear = selectedTargetAssets()
        guard !assetsToClear.isEmpty else { return }
        let ids = assetsToClear.map { $0.localIdentifier }
        PHPhotoLibrary.shared().performChanges({
            for asset in assetsToClear { PHAssetChangeRequest(for: asset).location = nil }
        }) { ok, _ in
            DispatchQueue.main.async {
                if ok {
                    GeolocationCache.shared.invalidate()
                    self.geoRefreshTick += 1
                    self.refreshSelectedAssetsAfterGPSChange(ids)
                    self.gpsStatusToast = "GPS removed from \(assetsToClear.count) photo(s)"
                    DispatchQueue.main.asyncAfter(deadline: .now() + 2.8) { self.gpsStatusToast = "" }
                }
            }
        }
    }
}
