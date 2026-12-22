import SwiftUI
import MapKit
import UIKit

/// A route marker on the overview map.
struct MapRoutePin: Identifiable, Hashable {
    let id: UUID
    let latitude: Double
    let longitude: Double
    let title: String
    let difficulty: Difficulty?

    var coordinate: CLLocationCoordinate2D { .init(latitude: latitude, longitude: longitude) }

    init?(route: Route) {
        guard let c = route.startCoordinate else { return nil }
        id = route.id
        latitude = c.latitude
        longitude = c.longitude
        title = route.name
        difficulty = route.difficulty
    }
}

/// A one-off camera move. A new value (new `id`) triggers the move once.
struct MapCameraRequest: Equatable {
    enum Kind {
        case fitContent
        case userLocation
        case followUser
        case romania
    }
    let kind: Kind
    let id = UUID()

    static func == (a: MapCameraRequest, b: MapCameraRequest) -> Bool { a.id == b.id }
}

enum MapGeo {
    static let romaniaRegion = MKCoordinateRegion(
        center: CLLocationCoordinate2D(latitude: 45.9, longitude: 24.9),
        span: MKCoordinateSpan(latitudeDelta: 5.2, longitudeDelta: 7.8)
    )
    /// Route line colour (the map tiles are always light, so the light-mode brand blue).
    static let routeColor = UIColor(hex: 0x2E5072)
    static let trackColor = UIColor(hex: 0xE8762D)
}

final class MapRoutePinAnnotation: NSObject, MKAnnotation {
    let pin: MapRoutePin
    let coordinate: CLLocationCoordinate2D
    let title: String?

    init(pin: MapRoutePin) {
        self.pin = pin
        self.coordinate = pin.coordinate
        self.title = pin.title
        super.init()
    }
}

final class MapEndpointAnnotation: NSObject, MKAnnotation {
    enum Kind { case start, end }
    let kind: Kind
    let coordinate: CLLocationCoordinate2D
    let title: String?

    init(kind: Kind, coordinate: CLLocationCoordinate2D) {
        self.kind = kind
        self.coordinate = coordinate
        self.title = kind == .start ? "Start" : "Final"
        super.init()
    }
}

/// MKMapView with Mapbox Outdoors tiles (disk-cached, offline-capable),
/// route polylines, start/finish flags, clustered route pins, the recorded
/// GPS track and the user's location.
struct MapTrailMapView: UIViewRepresentable {
    var routeSegments: [[CLLocationCoordinate2D]] = []
    var startCoordinate: CLLocationCoordinate2D? = nil
    var endCoordinate: CLLocationCoordinate2D? = nil
    var pins: [MapRoutePin] = []
    var trackCoordinates: [CLLocationCoordinate2D] = []
    var showsUserLocation: Bool = true
    var isInteractive: Bool = true
    var cameraRequest: MapCameraRequest? = nil
    var onSelectPin: ((UUID) -> Void)? = nil

    func makeCoordinator() -> Coordinator { Coordinator() }

    func makeUIView(context: Context) -> MKMapView {
        let map = MKMapView(frame: .zero)
        map.delegate = context.coordinator
        map.showsCompass = true
        map.showsScale = true
        map.isPitchEnabled = false
        map.register(MKMarkerAnnotationView.self, forAnnotationViewWithReuseIdentifier: Coordinator.pinReuseID)
        map.register(MKMarkerAnnotationView.self, forAnnotationViewWithReuseIdentifier: Coordinator.endpointReuseID)
        map.register(MKMarkerAnnotationView.self, forAnnotationViewWithReuseIdentifier: MKMapViewDefaultClusterAnnotationViewReuseIdentifier)
        map.addOverlay(MapCachedTileOverlay.make(), level: .aboveLabels)
        map.setRegion(MapGeo.romaniaRegion, animated: false)
        map.setCameraZoomRange(MKMapView.CameraZoomRange(maxCenterCoordinateDistance: 2_500_000), animated: false)
        context.coordinator.mapView = map
        return map
    }

    func updateUIView(_ map: MKMapView, context: Context) {
        let c = context.coordinator
        c.onSelectPin = onSelectPin
        map.isScrollEnabled = isInteractive
        map.isZoomEnabled = isInteractive
        map.isRotateEnabled = isInteractive
        if map.showsUserLocation != showsUserLocation { map.showsUserLocation = showsUserLocation }

        let routeChanged = c.syncRoute(segments: routeSegments, start: startCoordinate, end: endCoordinate)
        let pinsChanged = c.syncPins(pins)
        c.syncTrack(trackCoordinates)

        if let req = cameraRequest, req.id != c.lastCameraRequestID {
            c.lastCameraRequestID = req.id
            c.apply(req.kind)
        } else if (routeChanged || pinsChanged) && !c.didInitialFit && c.hasContent {
            c.didInitialFit = true
            c.scheduleInitialFit()
        }
    }

    static func dismantleUIView(_ map: MKMapView, coordinator: Coordinator) {
        map.delegate = nil
    }

    final class Coordinator: NSObject, MKMapViewDelegate {
        static let pinReuseID = "alpora.route.pin"
        static let endpointReuseID = "alpora.route.endpoint"
        static let clusterID = "alpora.route"

        weak var mapView: MKMapView?
        var onSelectPin: ((UUID) -> Void)?
        var lastCameraRequestID: UUID?
        var didInitialFit = false

        private var routeSignature = 0
        private var routeOverlays: [MKPolyline] = []
        private var endpointAnnotations: [MapEndpointAnnotation] = []
        private var pinAnnotations: [UUID: MapRoutePinAnnotation] = [:]
        /// Finished pieces of the recorded track (~200 points each) plus one
        /// short tail that is replaced at every new point.
        private var trackOverlays: [MKPolyline] = []
        private var trackTail: MKPolyline?
        private var trackTailStart = 0
        private var trackRenderedCount = 0
        private var pendingUserCenter = false

        var hasContent: Bool { !routeOverlays.isEmpty || !pinAnnotations.isEmpty }

        // MARK: Sync

        /// Returns true when the route geometry changed.
        func syncRoute(segments: [[CLLocationCoordinate2D]], start: CLLocationCoordinate2D?, end: CLLocationCoordinate2D?) -> Bool {
            var h = Hasher()
            h.combine(segments.count)
            for s in segments {
                h.combine(s.count)
                if let f = s.first { h.combine(f.latitude); h.combine(f.longitude) }
                if let l = s.last { h.combine(l.latitude); h.combine(l.longitude) }
            }
            h.combine(start?.latitude); h.combine(start?.longitude)
            h.combine(end?.latitude); h.combine(end?.longitude)
            let sig = h.finalize()
            guard sig != routeSignature, let map = mapView else { return false }
            routeSignature = sig

            map.removeOverlays(routeOverlays)
            map.removeAnnotations(endpointAnnotations)
            routeOverlays = []
            endpointAnnotations = []

            var casings: [MKPolyline] = []
            var lines: [MKPolyline] = []
            for seg in segments where seg.count >= 2 {
                let casing = MKPolyline(coordinates: seg, count: seg.count)
                casing.title = "casing"
                let line = MKPolyline(coordinates: seg, count: seg.count)
                line.title = "route"
                casings.append(casing)
                lines.append(line)
            }
            routeOverlays = casings + lines
            map.addOverlays(casings, level: .aboveLabels)
            map.addOverlays(lines, level: .aboveLabels)

            if let start { endpointAnnotations.append(MapEndpointAnnotation(kind: .start, coordinate: start)) }
            if let end, let start, CLLocation(latitude: end.latitude, longitude: end.longitude)
                .distance(from: CLLocation(latitude: start.latitude, longitude: start.longitude)) > 40 {
                endpointAnnotations.append(MapEndpointAnnotation(kind: .end, coordinate: end))
            }
            map.addAnnotations(endpointAnnotations)
            return true
        }

        /// Returns true when the set of pins changed.
        func syncPins(_ pins: [MapRoutePin]) -> Bool {
            guard let map = mapView else { return false }
            let newIds = Set(pins.map(\.id))
            let oldIds = Set(pinAnnotations.keys)
            guard newIds != oldIds else { return false }
            let removed = oldIds.subtracting(newIds).compactMap { pinAnnotations.removeValue(forKey: $0) }
            map.removeAnnotations(removed)
            var added: [MapRoutePinAnnotation] = []
            for p in pins where pinAnnotations[p.id] == nil {
                let a = MapRoutePinAnnotation(pin: p)
                pinAnnotations[p.id] = a
                added.append(a)
            }
            map.addAnnotations(added)
            return true
        }

        /// Draws the recorded track, redrawing only its last ~200 points.
        func syncTrack(_ coords: [CLLocationCoordinate2D]) {
            guard let map = mapView else { return }
            if coords.count < trackRenderedCount {
                map.removeOverlays(trackOverlays)
                if let trackTail { map.removeOverlay(trackTail) }
                trackOverlays = []
                trackTail = nil
                trackTailStart = 0
                trackRenderedCount = 0
            }
            guard coords.count > trackRenderedCount, coords.count >= 2 else { return }
            let chunk = Array(coords[trackTailStart...])
            let line = MKPolyline(coordinates: chunk, count: chunk.count)
            line.title = "track"
            // New tail first, then the old one goes away: no flicker.
            map.addOverlay(line, level: .aboveLabels)
            if let trackTail { map.removeOverlay(trackTail) }
            if chunk.count >= 200 {
                trackOverlays.append(line)
                trackTail = nil
                trackTailStart = coords.count - 1
            } else {
                trackTail = line
            }
            trackRenderedCount = coords.count
        }

        // MARK: Camera

        /// The first fit waits until the map has a real size.
        func scheduleInitialFit() {
            Task { @MainActor [weak self] in
                for _ in 0..<20 {
                    try? await Task.sleep(nanoseconds: 50_000_000)
                    guard let self, let map = self.mapView else { return }
                    if map.bounds.width >= 10 { break }
                }
                self?.fitContent(animated: false)
            }
        }

        func apply(_ kind: MapCameraRequest.Kind) {
            guard let map = mapView else { return }
            switch kind {
            case .fitContent:
                fitContent(animated: true)
            case .romania:
                map.setUserTrackingMode(.none, animated: false)
                map.setRegion(MapGeo.romaniaRegion, animated: true)
            case .userLocation:
                if let loc = map.userLocation.location {
                    centerOnUser(loc.coordinate)
                } else {
                    pendingUserCenter = true
                }
            case .followUser:
                map.setUserTrackingMode(.follow, animated: true)
            }
        }

        private func centerOnUser(_ c: CLLocationCoordinate2D) {
            guard let map = mapView else { return }
            let region = MKCoordinateRegion(center: c, latitudinalMeters: 2500, longitudinalMeters: 2500)
            map.setRegion(region, animated: true)
        }

        func fitContent(animated: Bool) {
            guard let map = mapView else { return }
            map.setUserTrackingMode(.none, animated: false)
            var rect = MKMapRect.null
            for o in routeOverlays { rect = rect.union(o.boundingMapRect) }
            if rect.isNull {
                for a in pinAnnotations.values {
                    let p = MKMapPoint(a.coordinate)
                    rect = rect.union(MKMapRect(x: p.x, y: p.y, width: 1, height: 1))
                }
            }
            if rect.isNull {
                map.setRegion(MapGeo.romaniaRegion, animated: animated)
                return
            }
            // Never zoom in closer than ~1.5 km across.
            let minSide = MKMapPointsPerMeterAtLatitude(map.centerCoordinate.latitude) * 1500
            if rect.size.width < minSide || rect.size.height < minSide {
                let w = max(rect.size.width, minSide), hgt = max(rect.size.height, minSide)
                rect = MKMapRect(x: rect.midX - w / 2, y: rect.midY - hgt / 2, width: w, height: hgt)
            }
            map.setVisibleMapRect(rect, edgePadding: UIEdgeInsets(top: 48, left: 32, bottom: 48, right: 32), animated: animated)
        }

        // MARK: MKMapViewDelegate

        func mapView(_ mapView: MKMapView, rendererFor overlay: MKOverlay) -> MKOverlayRenderer {
            if let tiles = overlay as? MKTileOverlay {
                return MKTileOverlayRenderer(tileOverlay: tiles)
            }
            if let line = overlay as? MKPolyline {
                let r = MKPolylineRenderer(polyline: line)
                r.lineCap = .round
                r.lineJoin = .round
                switch line.title {
                case "casing":
                    r.strokeColor = UIColor.white.withAlphaComponent(0.9)
                    r.lineWidth = 8
                case "track":
                    r.strokeColor = MapGeo.trackColor
                    r.lineWidth = 5
                default:
                    r.strokeColor = MapGeo.routeColor
                    r.lineWidth = 4.5
                }
                return r
            }
            return MKOverlayRenderer(overlay: overlay)
        }

        func mapView(_ mapView: MKMapView, viewFor annotation: MKAnnotation) -> MKAnnotationView? {
            if annotation is MKUserLocation { return nil }

            if let cluster = annotation as? MKClusterAnnotation {
                let view = mapView.dequeueReusableAnnotationView(withIdentifier: MKMapViewDefaultClusterAnnotationViewReuseIdentifier, for: cluster)
                if let marker = view as? MKMarkerAnnotationView {
                    marker.markerTintColor = MapGeo.routeColor
                    marker.glyphText = "\(cluster.memberAnnotations.count)"
                    marker.titleVisibility = .hidden
                    marker.subtitleVisibility = .hidden
                    marker.canShowCallout = false
                }
                return view
            }

            if let pinAnnotation = annotation as? MapRoutePinAnnotation {
                let view = mapView.dequeueReusableAnnotationView(withIdentifier: Self.pinReuseID, for: pinAnnotation)
                if let marker = view as? MKMarkerAnnotationView {
                    marker.clusteringIdentifier = Self.clusterID
                    marker.markerTintColor = pinAnnotation.pin.difficulty.map { UIColor($0.color) } ?? MapGeo.routeColor
                    marker.glyphImage = UIImage(systemName: "figure.hiking")
                    marker.glyphText = nil
                    marker.titleVisibility = .adaptive
                    marker.subtitleVisibility = .hidden
                    marker.displayPriority = .defaultHigh
                    marker.canShowCallout = false
                }
                return view
            }

            if let endpoint = annotation as? MapEndpointAnnotation {
                let view = mapView.dequeueReusableAnnotationView(withIdentifier: Self.endpointReuseID, for: endpoint)
                if let marker = view as? MKMarkerAnnotationView {
                    marker.clusteringIdentifier = nil
                    marker.displayPriority = .required
                    marker.markerTintColor = endpoint.kind == .start ? UIColor(hex: 0x3F8F5B) : UIColor(hex: 0xD64545)
                    marker.glyphImage = UIImage(systemName: endpoint.kind == .start ? "flag.fill" : "flag.checkered")
                    marker.glyphText = nil
                    marker.titleVisibility = .adaptive
                    marker.canShowCallout = false
                }
                return view
            }
            return nil
        }

        func mapView(_ mapView: MKMapView, didSelect view: MKAnnotationView) {
            if let cluster = view.annotation as? MKClusterAnnotation {
                mapView.deselectAnnotation(cluster, animated: false)
                mapView.showAnnotations(cluster.memberAnnotations, animated: true)
            } else if let pin = view.annotation as? MapRoutePinAnnotation {
                mapView.deselectAnnotation(pin, animated: false)
                onSelectPin?(pin.pin.id)
            }
        }

        func mapView(_ mapView: MKMapView, didUpdate userLocation: MKUserLocation) {
            if pendingUserCenter, let loc = userLocation.location {
                pendingUserCenter = false
                centerOnUser(loc.coordinate)
            }
        }
    }
}

/// "© Mapbox © OpenStreetMap" (required attribution for the Mapbox tiles).
struct MapAttributionLabel: View {
    var body: some View {
        HStack(spacing: 4) {
            Link("© Mapbox", destination: URL(string: "https://www.mapbox.com/about/maps/")!)
            Link("© OpenStreetMap", destination: URL(string: "https://www.openstreetmap.org/copyright")!)
        }
        .font(.system(size: 10, weight: .medium))
        .foregroundStyle(Color(UIColor.darkGray))
        .padding(.horizontal, 6).padding(.vertical, 3)
        .background(Color.white.opacity(0.8), in: RoundedRectangle(cornerRadius: 5, style: .continuous))
        .accessibilityLabel("Hartă © Mapbox © OpenStreetMap")
    }
}

/// Round floating map button.
struct MapControlButton: View {
    let systemImage: String
    let label: String
    let action: () -> Void

    var body: some View {
        Button(action: action) {
            Image(systemName: systemImage)
                .font(.system(size: 17, weight: .semibold))
                .frame(width: 44, height: 44)
                .background(.regularMaterial, in: Circle())
                .shadow(color: .black.opacity(0.15), radius: 4, y: 2)
        }
        .foregroundStyle(Brand.primary)
        .accessibilityLabel(label)
    }
}

/// The map plus attribution and recentre buttons. Use this in screens.
struct MapTrailMapPanel: View {
    var routeSegments: [[CLLocationCoordinate2D]] = []
    var startCoordinate: CLLocationCoordinate2D? = nil
    var endCoordinate: CLLocationCoordinate2D? = nil
    var pins: [MapRoutePin] = []
    var trackCoordinates: [CLLocationCoordinate2D] = []
    var showsUserLocation: Bool = true
    var isInteractive: Bool = true
    var showsControls: Bool = true
    /// Optional external camera control (e.g. "follow me" when recording).
    var camera: Binding<MapCameraRequest?>? = nil
    var onSelectPin: ((UUID) -> Void)? = nil

    @State private var ownCamera: MapCameraRequest?
    @State private var showLocationDenied = false

    private var cameraBinding: Binding<MapCameraRequest?> { camera ?? $ownCamera }

    var body: some View {
        MapTrailMapView(routeSegments: routeSegments,
                        startCoordinate: startCoordinate,
                        endCoordinate: endCoordinate,
                        pins: pins,
                        trackCoordinates: trackCoordinates,
                        showsUserLocation: showsUserLocation,
                        isInteractive: isInteractive,
                        cameraRequest: cameraBinding.wrappedValue,
                        onSelectPin: onSelectPin)
            .overlay(alignment: .bottomLeading) {
                MapAttributionLabel().padding(6)
            }
            .overlay(alignment: .topTrailing) {
                if showsControls {
                    VStack(spacing: 10) {
                        MapControlButton(systemImage: "location.fill", label: "Locația mea") {
                            if MapLocationProvider.shared.isDenied {
                                showLocationDenied = true
                                return
                            }
                            MapLocationProvider.shared.requestLocation()
                            cameraBinding.wrappedValue = MapCameraRequest(kind: .userLocation)
                        }
                        MapControlButton(systemImage: routeSegments.isEmpty ? "map" : "point.topleft.down.to.point.bottomright.curvepath",
                                         label: routeSegments.isEmpty ? "Arată toate traseele" : "Arată tot traseul") {
                            cameraBinding.wrappedValue = MapCameraRequest(kind: .fitContent)
                        }
                    }
                    .padding(10)
                }
            }
            .alert("Localizarea e oprită pentru Alpora", isPresented: $showLocationDenied) {
                Button("Setări") {
                    if let url = URL(string: UIApplication.openSettingsURLString) { UIApplication.shared.open(url) }
                }
                Button("Anulează", role: .cancel) {}
            } message: {
                Text("Activeaz-o din Setări ca să te vezi pe hartă.")
            }
    }
}
