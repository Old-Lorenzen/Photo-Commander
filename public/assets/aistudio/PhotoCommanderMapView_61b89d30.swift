import CoreLocation

final class GeolocationCache: @unchecked Sendable {
    static let shared = GeolocationCache()
    private let lock = NSLock()
    private var coordsByID: [String: (lat: Double, lon: Double)] = [:]
    private var placeByBucket: [String: String] = [:]
    private var inFlightBuckets: Set<String> = []
    private var cachedAnnKey: String = ""
    private var cachedAnnotations: [PhotoAnnotation] = []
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
        lock.lock(); cachedAnnKey = ""; cachedAnnotations = []; coordsByID.removeAll(); lock.unlock()
        try? FileManager.default.removeItem(at: coordsURL)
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
            } else if let loc = asset.location {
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
    let focusCoord: CLLocationCoordinate2D?
    let focusTrigger: Int
    var onSelect: (PHAsset) -> Void
    var onDoubleClick: (PHAsset) -> Void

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
        map.addGestureRecognizer(dbl)
        return map
    }

    func updateNSView(_ map: MKMapView, context: Context) {
        context.coordinator.parent = self
        let desiredType: MKMapType = mapStyleIndex == 0 ? .standard : (mapStyleIndex == 1 ? .hybrid : .satellite)
        if map.mapType != desiredType { map.mapType = desiredType }

        if context.coordinator.allAnnotations.count != annotations.count ||
            context.coordinator.allAnnotations.first?.asset.localIdentifier != annotations.first?.asset.localIdentifier {
            context.coordinator.allAnnotations = annotations
            if let fc = focusCoord {
                map.setRegion(MKCoordinateRegion(center: fc, span: MKCoordinateSpan(latitudeDelta: 0.02, longitudeDelta: 0.02)), animated: false)
            } else if !annotations.isEmpty {
                let lats = annotations.map { $0.coordinate.latitude }, lons = annotations.map { $0.coordinate.longitude }
                let minLat = lats.min()!, maxLat = lats.max()!, minLon = lons.min()!, maxLon = lons.max()!
                let center = CLLocationCoordinate2D(latitude: (minLat + maxLat) * 0.5, longitude: (minLon + maxLon) * 0.5)
                let span = MKCoordinateSpan(latitudeDelta: max(0.05, (maxLat - minLat) * 1.35), longitudeDelta: max(0.05, (maxLon - minLon) * 1.35))
                map.setRegion(MKCoordinateRegion(center: center, span: span), animated: false)
            }
            context.coordinator.refreshVisibleClusters(in: map)
        }
        if context.coordinator.lastFocusTrigger != focusTrigger, let fc = focusCoord {
            context.coordinator.lastFocusTrigger = focusTrigger
            map.setRegion(MKCoordinateRegion(center: fc, span: MKCoordinateSpan(latitudeDelta: 0.015, longitudeDelta: 0.015)), animated: true)
        }
    }

    final class Coordinator: NSObject, MKMapViewDelegate {
        var parent: ClusteredMapView
        var allAnnotations: [PhotoAnnotation] = []
        weak var selectedAnnotation: PhotoAnnotation?
        var lastFocusTrigger: Int = 0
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
        }

        func mapView(_ mapView: MKMapView, viewFor annotation: MKAnnotation) -> MKAnnotationView? {
            if let cluster = annotation as? MapBucketCluster {
                let v = mapView.dequeueReusableAnnotationView(withIdentifier: "bucket") as? MKMarkerAnnotationView
                    ?? MKMarkerAnnotationView(annotation: cluster, reuseIdentifier: "bucket")
                v.annotation = cluster
                v.markerTintColor = .systemOrange
                v.glyphText = cluster.count >= 1000 ? String(format: "%.1fk", Double(cluster.count) / 1000.0) : "\(cluster.count)"
                v.canShowCallout = false
                return v
            }
            guard let photoAnn = annotation as? PhotoAnnotation else { return nil }
            let v = mapView.dequeueReusableAnnotationView(withIdentifier: "pin") as? MKMarkerAnnotationView
                ?? MKMarkerAnnotationView(annotation: photoAnn, reuseIdentifier: "pin")
            v.annotation = photoAnn
            v.markerTintColor = .systemOrange
            v.glyphImage = NSImage(systemSymbolName: "camera.fill", accessibilityDescription: nil)
            v.canShowCallout = true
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
    @State private var mapStyleIndex: Int = 1
    @State private var focusTrigger: Int = 0

    @State private var cachedPlaceLabel: String = ""
    var annotations: [PhotoAnnotation] {
        GeolocationCache.shared.annotations(for: store.assets)
    }

    var body: some View {
        ZStack {
            let pins = annotations
            if pins.isEmpty {
                VStack(spacing: 8) {
                    Image(systemName: "map").font(.largeTitle).foregroundColor(.secondary)
                    Text("No GPS location data in this album").foregroundColor(.secondary)
                }.frame(maxWidth: .infinity, maxHeight: .infinity).background(Color(white: 0.11))
            } else {
                ClusteredMapView(
                    annotations: pins,
                    mapStyleIndex: mapStyleIndex,
                    focusCoord: store.selectedAsset?.location?.coordinate,
                    focusTrigger: focusTrigger,
                    onSelect: { asset in
                        store.selectedAssetIDs = [asset.localIdentifier]
                        store.selectAsset(asset)
                    },
                    onDoubleClick: { asset in
                        store.selectAsset(asset)
                        onEditPhoto(asset)
                    }
                )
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
                HStack {
                    Picker("", selection: $mapStyleIndex) {
                        Text("Standard").tag(0)
                        Text("Hybrid").tag(1)
                        Text("Satellit").tag(2)
                    }
                    .pickerStyle(.segmented)
                    .frame(width: 210)
                    .padding(6)
                    .background(.ultraThinMaterial, in: RoundedRectangle(cornerRadius: 8))

                    if store.selectedAsset?.location != nil {
                        Button(action: { focusTrigger += 1 }) {
                            Label("Zoom til valgt", systemImage: "location.fill")
                                .font(.caption.bold())
                        }
                        .buttonStyle(.borderedProminent)
                        .tint(.orange)
                        .controlSize(.small)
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
        .onChange(of: store.selectedAsset?.localIdentifier) { _, _ in
            guard let c = store.selectedAsset?.location?.coordinate else { cachedPlaceLabel = ""; return }
            if let hit = GeolocationCache.shared.placeName(for: c, completion: { cachedPlaceLabel = $0 }) {
                cachedPlaceLabel = hit
            } else {
                cachedPlaceLabel = ""
            }
        }
    }
}
