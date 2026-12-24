import Foundation
import CoreLocation
import UIKit
import Observation
import AudioToolbox
import UserNotifications

/// The planned trail as one polyline, for "how far am I from it" and
/// "how much is left" (MultiLineString pieces are joined without the gaps).
///
/// The pieces of a MultiLineString are often stored out of walking order or as
/// branches, so a jump between two consecutive pieces is usually NOT a missing
/// section. Only the shortest links between groups of pieces that touch nothing
/// else count as sections without data.
struct TrackingRouteLine {
    /// Pieces closer than this belong together (80 m off-route threshold on each side).
    private static let connectedDistance = 160.0
    /// How far from a missing section's straight line the alert is silenced.
    private static let missingSectionCorridor = 150.0

    private let points: [CLLocationCoordinate2D]
    /// Distance along the trail at each point (meters).
    private let cumulative: [Double]
    /// Index i where i -> i+1 is a jump between two separate pieces.
    private let gaps: Set<Int>
    /// Straight links across sections missing from the map data.
    private let missingSections: [(CLLocationCoordinate2D, CLLocationCoordinate2D)]
    let totalMeters: Double
    /// False when consecutive pieces don't meet: "distance along" is then meaningless.
    let isInWalkingOrder: Bool

    init?(segments: [[CLLocationCoordinate2D]]) {
        var pts: [CLLocationCoordinate2D] = []
        var cum: [Double] = []
        var gaps = Set<Int>()
        var total = 0.0
        var ordered = true
        let pieces = segments.filter { !$0.isEmpty }
        for seg in pieces {
            if let last = pts.last {
                gaps.insert(pts.count - 1)
                if Self.meters(last, seg[0]) > 200 { ordered = false }
            }
            for (j, p) in seg.enumerated() {
                if j > 0 { total += Self.meters(seg[j - 1], p) }
                pts.append(p)
                cum.append(total)
            }
        }
        guard pts.count >= 2 else { return nil }
        points = pts
        cumulative = cum
        self.gaps = gaps
        totalMeters = total
        isInWalkingOrder = ordered
        missingSections = Self.findMissingSections(pieces)
    }

    /// True when `c` is next to a section that is missing from the map data.
    func isInMissingSection(_ c: CLLocationCoordinate2D) -> Bool {
        missingSections.contains { Self.distance(from: c, toSegment: $0.0, $0.1) <= Self.missingSectionCorridor }
    }

    /// Groups the pieces that lie close together, then links the groups by
    /// their shortest connections (a minimum spanning tree).
    private static func findMissingSections(_ pieces: [[CLLocationCoordinate2D]]) -> [(CLLocationCoordinate2D, CLLocationCoordinate2D)] {
        guard pieces.count > 1 else { return [] }
        var links: [(i: Int, j: Int, d: Double, a: CLLocationCoordinate2D, b: CLLocationCoordinate2D)] = []
        for i in 0..<(pieces.count - 1) {
            for j in (i + 1)..<pieces.count {
                let l = shortestLink(pieces[i], pieces[j])
                links.append((i, j, l.d, l.a, l.b))
            }
        }
        links.sort { $0.d < $1.d }
        var group = Array(pieces.indices)
        var missing: [(CLLocationCoordinate2D, CLLocationCoordinate2D)] = []
        for l in links where group[l.i] != group[l.j] {
            let old = group[l.j], new = group[l.i]
            for k in group.indices where group[k] == old { group[k] = new }
            if l.d > connectedDistance { missing.append((l.a, l.b)) }
        }
        return missing
    }

    /// Shortest link between two pieces (each vertex against the other's segments).
    private static func shortestLink(_ p: [CLLocationCoordinate2D], _ q: [CLLocationCoordinate2D])
        -> (d: Double, a: CLLocationCoordinate2D, b: CLLocationCoordinate2D) {
        var best = (d: Double.greatestFiniteMagnitude, a: p[0], b: q[0])
        for (from, to) in [(p, q), (q, p)] {
            for v in from {
                for k in to.indices {
                    let d = distance(from: v, toSegment: to[k], to[min(k + 1, to.count - 1)])
                    if d < best.d { best = (d, v, to[k]) }
                }
                // Close enough to be connected: the exact link doesn't matter.
                if best.d <= connectedDistance { return best }
            }
        }
        return best
    }

    /// Meters from `c` to the segment a-b (flat approximation, fine at trail scale).
    private static func distance(from c: CLLocationCoordinate2D, toSegment a: CLLocationCoordinate2D, _ b: CLLocationCoordinate2D) -> Double {
        let mx = 111_320.0 * cos(c.latitude * .pi / 180), my = 110_540.0
        let ax = (a.longitude - c.longitude) * mx, ay = (a.latitude - c.latitude) * my
        let dx = (b.longitude - a.longitude) * mx, dy = (b.latitude - a.latitude) * my
        let len2 = dx * dx + dy * dy
        let t = len2 > 0 ? max(0, min(1, -(ax * dx + ay * dy) / len2)) : 0
        let px = ax + t * dx, py = ay + t * dy
        return (px * px + py * py).squareRoot()
    }

    static func meters(_ a: CLLocationCoordinate2D, _ b: CLLocationCoordinate2D) -> Double {
        CLLocation(latitude: a.latitude, longitude: a.longitude)
            .distance(from: CLLocation(latitude: b.latitude, longitude: b.longitude))
    }

    /// Nearest point of the trail to `c`: distance to it and distance along
    /// the trail. On loops/out-and-back trails we prefer the match closest to
    /// the previous progress so the "remaining" figure doesn't jump.
    func match(_ c: CLLocationCoordinate2D, previousProgress: Double) -> (distance: Double, along: Double) {
        let lat0 = c.latitude * .pi / 180
        let mx = 111_320.0 * cos(lat0)
        let my = 110_540.0
        var candidates: [(d: Double, along: Double)] = []
        candidates.reserveCapacity(points.count)
        var best = Double.greatestFiniteMagnitude
        for i in 0..<(points.count - 1) where !gaps.contains(i) {
            let a = points[i], b = points[i + 1]
            let ax = (a.longitude - c.longitude) * mx, ay = (a.latitude - c.latitude) * my
            let bx = (b.longitude - c.longitude) * mx, by = (b.latitude - c.latitude) * my
            let dx = bx - ax, dy = by - ay
            let len2 = dx * dx + dy * dy
            var t = 0.0
            if len2 > 0 { t = max(0, min(1, -(ax * dx + ay * dy) / len2)) }
            let px = ax + t * dx, py = ay + t * dy
            let d = (px * px + py * py).squareRoot()
            let along = cumulative[i] + t * (cumulative[i + 1] - cumulative[i])
            candidates.append((d: d, along: along))
            best = min(best, d)
        }
        guard best < .greatestFiniteMagnitude else { return (distance: best, along: previousProgress) }
        var chosenAlong = previousProgress
        var chosenGap = Double.greatestFiniteMagnitude
        for cand in candidates where cand.d <= best + 25 {
            // Hikers move forward along the trail: going "back" costs 4x.
            let gap = cand.along >= previousProgress - 30
                ? abs(cand.along - previousProgress)
                : (previousProgress - cand.along) * 4
            if gap < chosenGap {
                chosenGap = gap
                chosenAlong = cand.along
            }
        }
        return (distance: best, along: chosenAlong)
    }
}

/// Whether the finished recording was written to disk.
enum TrackingSaveState { case none, saved, tooShort, failed }

/// GPS recording on a trail. Keeps working with the screen locked
/// (background location only while recording, blue indicator shown).
///
/// There is one shared manager, so a recording survives its screen. It is also
/// written to disk while it runs (`TrackingCheckpointStore`) and continued
/// after a crash or force-quit by `resumeInterruptedRecordingIfNeeded()`.
/// Use it from the main thread.
@Observable
final class TrackingManager: NSObject, CLLocationManagerDelegate {
    enum Phase { case idle, recording, paused, finished }

    static let shared = TrackingManager()

    /// After a longer interruption the recording comes back paused, so a drive
    /// home with a dead battery is not recorded as part of the hike.
    private static let autoResumeLimit: TimeInterval = 3600

    /// Off-route alert threshold (meters from the trail line).
    static let offRouteThreshold = 80.0
    static let backOnRouteThreshold = 60.0

    private(set) var phase: Phase = .idle
    private(set) var authorization: CLAuthorizationStatus = .notDetermined
    private(set) var permissionDenied = false
    private(set) var currentLocation: CLLocation?
    private(set) var track: [CLLocationCoordinate2D] = []
    private(set) var distanceMeters: Double = 0
    private(set) var elevationGain: Double = 0
    private(set) var altitude: Double?
    private(set) var maxAltitude: Double?
    private(set) var distanceFromRoute: Double?
    private(set) var isOffRoute = false
    private(set) var progressMeters: Double = 0
    private(set) var startDate: Date?
    private(set) var endDate: Date?
    private(set) var routeLengthMeters: Double = 0
    private(set) var hasRouteLine = false
    /// The trail being recorded (or prepared).
    private(set) var activeRoute: Route?
    /// "Locație precisă" is off: GPS fixes are kilometres wide and unusable.
    private(set) var needsPreciseLocation = false
    /// Since when no usable GPS fix came in (nil while the signal is good).
    private(set) var gpsWeakSince: Date?
    /// The off-route alert is armed only after the hiker reached the trail.
    private(set) var hasBeenOnRoute = false
    /// Next to a trail section that is missing from the map data.
    private(set) var isInMissingSection = false
    private(set) var saveState: TrackingSaveState = .none

    @ObservationIgnored private let manager = CLLocationManager()
    @ObservationIgnored private var routeLine: TrackingRouteLine?
    @ObservationIgnored private var lastAccepted: CLLocation?
    @ObservationIgnored private var altitudeAnchor: Double?
    @ObservationIgnored private var lastOffRouteAlert: Date?
    @ObservationIgnored private var pausedTotal: TimeInterval = 0
    @ObservationIgnored private var pauseStart: Date?
    @ObservationIgnored private var pendingStart = false
    /// The recorded points with altitude and time (same order as `track`).
    @ObservationIgnored private var points: [TrackingPoint] = []
    @ObservationIgnored private var nextPointStartsSegment = true
    @ObservationIgnored private var checkpointedPoints = 0
    @ObservationIgnored private var lastCheckpoint = Date.distantPast
    @ObservationIgnored private var lastFix = Date.distantPast
    @ObservationIgnored private var watchdog: Timer?

    override init() {
        super.init()
        manager.delegate = self
        manager.activityType = .fitness
        manager.desiredAccuracy = kCLLocationAccuracyBest
        manager.distanceFilter = 5
        manager.pausesLocationUpdatesAutomatically = false
        authorization = manager.authorizationStatus
    }

    var isActive: Bool { phase == .recording || phase == .paused }

    /// Call at every launch (also when iOS relaunches the app in the
    /// background after a location change): continues the recording that was
    /// running when the app was killed, and starts the check-in retries.
    @MainActor
    static func resumeInterruptedRecordingIfNeeded() {
        RoutesCheckinQueue.shared.start()
        shared.restoreInterruptedRecording()
    }

    // MARK: Setup

    /// Prepares `route` for recording. A recording in progress is never replaced.
    func configure(route: Route) {
        guard phase == .idle else { return }
        // Called at every onAppear: don't analyse the same geometry again.
        if activeRoute?.id != route.id || routeLine == nil { prepare(route) }
        // Show the blue dot right away if we already have permission.
        if isAuthorized { manager.startUpdatingLocation() }
    }

    private func prepare(_ route: Route) {
        activeRoute = route
        routeLine = route.geojson.flatMap { TrackingRouteLine(segments: $0.segments) }
        hasRouteLine = routeLine != nil
        routeLengthMeters = routeLine?.totalMeters ?? (route.distanceKm ?? 0) * 1000
        if let rl = routeLine, let km = route.distanceKm, km > 0,
           rl.totalMeters < km * 500 || !rl.isInWalkingOrder {
            // Geometry much shorter than declared, or loose pieces / branches: trust the declared length.
            routeLengthMeters = km * 1000
        }
    }

    var isAuthorized: Bool {
        authorization == .authorizedWhenInUse || authorization == .authorizedAlways
    }

    // MARK: Controls

    func start() {
        guard phase == .idle else { return }
        permissionDenied = false
        needsPreciseLocation = false
        switch manager.authorizationStatus {
        case .notDetermined:
            pendingStart = true
            manager.requestWhenInUseAuthorization()
        case .denied, .restricted:
            permissionDenied = true
        default:
            beginRecordingIfPrecise()
        }
    }

    /// With "Locație precisă" off every fix would be rejected, so ask for it first.
    private func beginRecordingIfPrecise() {
        if manager.accuracyAuthorization == .fullAccuracy {
            beginRecording()
            return
        }
        manager.requestTemporaryFullAccuracyAuthorization(withPurposeKey: "Tracking") { [weak self] _ in
            DispatchQueue.main.async {
                guard let self else { return }
                if self.manager.accuracyAuthorization == .fullAccuracy {
                    self.beginRecording()
                } else {
                    self.needsPreciseLocation = true
                }
            }
        }
    }

    private func beginRecording() {
        guard phase == .idle, let route = activeRoute else { return }
        resetMetrics()
        let now = Date()
        phase = .recording
        startDate = now
        gpsWeakSince = now
        TrackingCheckpointStore.begin(route: route, state: checkpointState(startDate: now))
        lastCheckpoint = now
        startBackgroundUpdates()
        // Ask for "Always" only now, when the hiker starts a recording.
        if manager.authorizationStatus == .authorizedWhenInUse {
            manager.requestAlwaysAuthorization()
        }
        UNUserNotificationCenter.current().requestAuthorization(options: [.alert, .sound]) { _, _ in }
    }

    /// GPS updates can stop coming although nothing failed. With the app on screen, a restart
    /// brings them back (and gives a fix to someone standing still). Never in the background:
    /// with "When In Use" access iOS would not let the updates start again there.
    private func startWatchdog() {
        lastFix = Date()
        watchdog?.invalidate()
        watchdog = Timer.scheduledTimer(withTimeInterval: 10, repeats: true) { [weak self] _ in
            MainActor.assumeIsolated {
                guard let self, self.phase == .recording, self.isAuthorized,
                      UIApplication.shared.applicationState == .active,
                      Date().timeIntervalSince(self.lastFix) > 25 else { return }
                self.lastFix = Date()
                self.manager.stopUpdatingLocation()
                self.manager.startUpdatingLocation()
            }
        }
    }

    /// Doar pentru probă: punctele traseului, trimise în locul GPS-ului.
    private func walkTestRoute() {
        manager.stopUpdatingLocation()
        let points: [(Double, Double)] = [(45.35811, 22.87654), (45.35854, 22.87691), (45.35904, 22.87719), (45.35936, 22.87767), (45.35941, 22.87817), (45.35961, 22.87869), (45.36, 22.87912), (45.36036, 22.87958), (45.36075, 22.87993), (45.36113, 22.88033), (45.36141, 22.88083), (45.36186, 22.8812), (45.36216, 22.88169), (45.36238, 22.88223), (45.36265, 22.88275), (45.36314, 22.88279), (45.36361, 22.88305), (45.36393, 22.88353), (45.36391, 22.88411)]
        var index = 0
        Timer.scheduledTimer(withTimeInterval: 1.5, repeats: true) { [weak self] timer in
            guard let self, index < points.count else { timer.invalidate(); return }
            self.process(CLLocation(coordinate: CLLocationCoordinate2D(latitude: points[index].0, longitude: points[index].1),
                                    altitude: 2040 + Double(index) * 9.5, horizontalAccuracy: 5, verticalAccuracy: 4, timestamp: Date()))
            index += 1
        }
    }

    private func startBackgroundUpdates() {
        NSLog("PROBA pornire")
        if UserDefaults.standard.bool(forKey: "ProbaMers") { walkTestRoute(); return }
        startWatchdog()
        // Background updates only while recording (Info.plist has UIBackgroundModes=location).
        manager.allowsBackgroundLocationUpdates = true
        manager.showsBackgroundLocationIndicator = true
        // Already running for the blue dot: only a restart gives a new first fix, so someone
        // standing still does not see "Semnal GPS slab".
        manager.stopUpdatingLocation()
        manager.startUpdatingLocation()
        // If iOS closes the app, the next significant move relaunches it in the
        // background (needs "Always") and the recording continues.
        if UserDefaults.standard.bool(forKey: "ProbaFaraSemnificative") { NSLog("PROBA fara significant") } else {
            manager.startMonitoringSignificantLocationChanges()
        }
    }

    func pause() {
        guard phase == .recording else { return }
        phase = .paused
        pauseStart = Date()
        checkpoint()
    }

    func resume() {
        guard phase == .paused else { return }
        guard isAuthorized else {
            permissionDenied = true
            return
        }
        permissionDenied = false
        if let p = pauseStart { pausedTotal += Date().timeIntervalSince(p) }
        pauseStart = nil
        continueAfterBreak()
        phase = .recording
        // Not running yet if the recording was restored after a long interruption.
        startBackgroundUpdates()
        // The temporary precise location ends when the app is closed: ask again.
        // `locationManagerDidChangeAuthorization` clears the flag if it is granted.
        needsPreciseLocation = manager.accuracyAuthorization == .reducedAccuracy
        if needsPreciseLocation {
            manager.requestTemporaryFullAccuracyAuthorization(withPurposeKey: "Tracking") { _ in }
        }
        checkpoint()
    }

    /// The distance and climb made during a break are not part of the recording.
    private func continueAfterBreak() {
        lastAccepted = nil
        altitudeAnchor = nil
        nextPointStartsSegment = true
        gpsWeakSince = Date()
    }

    /// Stops recording and keeps the results for the summary.
    func finish() {
        guard phase == .recording || phase == .paused else { return }
        if let p = pauseStart { pausedTotal += Date().timeIntervalSince(p) }
        pauseStart = nil
        endDate = Date()
        phase = .finished
        stopUpdates()
        saveRecording()
    }

    /// Writes the finished recording to "Traseele mele înregistrate". The
    /// checkpoint is deleted only after that worked.
    func saveRecording() {
        guard phase == .finished, let route = activeRoute, let start = startDate, let end = endDate else { return }
        guard points.count >= 2 else {
            saveState = .tooShort
            TrackingCheckpointStore.clear()
            return
        }
        let recording = TrackingRecording(id: UUID(), routeId: route.id, routeName: route.name,
                                          mountainGroup: route.mountainGroup, startDate: start, endDate: end,
                                          movingSeconds: elapsed(at: end), distanceMeters: distanceMeters,
                                          elevationGain: elevationGain, maxAltitude: maxAltitude, points: points)
        if TrackingRecordingStore.save(recording) {
            saveState = .saved
            TrackingCheckpointStore.clear()
        } else {
            saveState = .failed
            // Comes back as a paused recording at the next launch.
            checkpoint(pausedAt: end)
        }
    }

    /// Stops and throws the recording away.
    func discard() {
        stopUpdates()
        TrackingCheckpointStore.clear()
        resetMetrics()
        phase = .idle
        if isAuthorized { manager.startUpdatingLocation() }
    }

    /// Leaves the summary, ready for another recording.
    func reset() {
        guard phase == .finished else { return }
        resetMetrics()
        phase = .idle
    }

    /// Stops the live position when the screen goes away (never a recording).
    func stopViewing() {
        if !isActive { stopUpdates() }
    }

    private func stopUpdates() {
        watchdog?.invalidate()
        watchdog = nil
        manager.stopUpdatingLocation()
        // An SOS / live share relies on the same wake-ups: leave them on then.
        let isSharing = MainActor.assumeIsolated { EmergencyLocationManager.shared.isSharing }
        if !isSharing { manager.stopMonitoringSignificantLocationChanges() }
        manager.allowsBackgroundLocationUpdates = false
        manager.showsBackgroundLocationIndicator = false
    }

    private func resetMetrics() {
        track = []
        distanceMeters = 0
        elevationGain = 0
        altitude = nil
        maxAltitude = nil
        distanceFromRoute = nil
        isOffRoute = false
        progressMeters = 0
        startDate = nil
        endDate = nil
        pausedTotal = 0
        pauseStart = nil
        lastAccepted = nil
        altitudeAnchor = nil
        lastOffRouteAlert = nil
        gpsWeakSince = nil
        hasBeenOnRoute = false
        isInMissingSection = false
        saveState = .none
        points = []
        nextPointStartsSegment = true
        checkpointedPoints = 0
        lastCheckpoint = .distantPast
    }

    // MARK: Checkpoints (recording in progress, on disk)

    private func checkpointState(startDate: Date, pausedAt: Date? = nil) -> TrackingCheckpointState {
        TrackingCheckpointState(savedAt: Date(), startDate: startDate, pausedTotal: pausedTotal,
                                pauseStart: pausedAt ?? pauseStart, distanceMeters: distanceMeters,
                                elevationGain: elevationGain, maxAltitude: maxAltitude,
                                progressMeters: progressMeters, hasBeenOnRoute: hasBeenOnRoute,
                                pointCount: points.count)
    }

    private func checkpoint(pausedAt: Date? = nil) {
        guard let start = startDate else { return }
        TrackingCheckpointStore.append(Array(points[checkpointedPoints...]),
                                       state: checkpointState(startDate: start, pausedAt: pausedAt))
        checkpointedPoints = points.count
        lastCheckpoint = Date()
    }

    private func checkpointIfDue() {
        if points.count - checkpointedPoints >= 15 || Date().timeIntervalSince(lastCheckpoint) >= 30 {
            checkpoint()
        }
    }

    private func restoreInterruptedRecording() {
        guard phase == .idle, let saved = TrackingCheckpointStore.load() else { return }
        stopUpdates()
        resetMetrics()
        prepare(saved.route)
        let state = saved.state
        points = saved.points
        track = points.map(\.coordinate)
        startDate = state.startDate
        pausedTotal = state.pausedTotal
        distanceMeters = state.distanceMeters
        elevationGain = state.elevationGain
        maxAltitude = state.maxAltitude
        progressMeters = state.progressMeters
        hasBeenOnRoute = state.hasBeenOnRoute
        continueAfterBreak()

        // The time without the app counts as a pause.
        let interruption = Date().timeIntervalSince(state.savedAt)
        if state.pauseStart == nil, isAuthorized, interruption < Self.autoResumeLimit {
            pausedTotal += max(0, interruption)
            phase = .recording
            needsPreciseLocation = manager.accuracyAuthorization == .reducedAccuracy
            startBackgroundUpdates()
        } else {
            pauseStart = state.pauseStart ?? state.savedAt
            phase = .paused
        }
        // Rewritten so the files hold exactly the restored points.
        TrackingCheckpointStore.rewrite(points: points, state: checkpointState(startDate: state.startDate))
        checkpointedPoints = points.count
        lastCheckpoint = Date()
    }

    // MARK: Metrics

    func elapsed(at now: Date) -> TimeInterval {
        guard let start = startDate else { return 0 }
        let end = endDate ?? now
        var paused = pausedTotal
        if let p = pauseStart { paused += end.timeIntervalSince(p) }
        return max(0, end.timeIntervalSince(start) - paused)
    }

    /// Estimated distance still to walk (meters), nil if unknown.
    var remainingMeters: Double? {
        guard routeLengthMeters > 0 else { return nil }
        if let line = routeLine, line.isInWalkingOrder {
            return max(0, routeLengthMeters - progressMeters)
        }
        return max(0, routeLengthMeters - distanceMeters)
    }

    // MARK: Location processing

    private func process(_ loc: CLLocation) {
        currentLocation = loc
        NSLog("PROBA fix faza=%@ ha=%.1f va=%.1f varsta=%.1f viteza=%.1f lat=%.5f", String(describing: phase), loc.horizontalAccuracy, loc.verticalAccuracy, -loc.timestamp.timeIntervalSinceNow, loc.speed, loc.coordinate.latitude)
        if abs(loc.timestamp.timeIntervalSinceNow) < 30 { lastFix = Date() }
        guard phase == .recording || phase == .paused else { return }
        guard loc.horizontalAccuracy >= 0, loc.horizontalAccuracy <= 50,
              abs(loc.timestamp.timeIntervalSinceNow) < 30 else {
            markGPSWeak()
            return
        }
        if gpsWeakSince != nil { gpsWeakSince = nil }
        defer { if phase == .recording { checkpointIfDue() } }

        var pointAltitude: Double?
        if loc.verticalAccuracy >= 0 && loc.verticalAccuracy <= 25 {
            altitude = loc.altitude
            pointAltitude = loc.altitude
            maxAltitude = max(maxAltitude ?? loc.altitude, loc.altitude)
            if phase == .recording { updateGain(loc.altitude) }
        }

        checkRoute(loc)
        guard phase == .recording else { return }

        if let last = lastAccepted {
            let d = loc.distance(from: last)
            guard d >= max(3, loc.horizontalAccuracy * 0.5) else { return }
            distanceMeters += d
        }
        lastAccepted = loc
        track.append(loc.coordinate)
        points.append(TrackingPoint(lat: loc.coordinate.latitude, lon: loc.coordinate.longitude,
                                    ele: pointAltitude, time: loc.timestamp,
                                    startsSegment: nextPointStartsSegment))
        nextPointStartsSegment = false
    }

    private func markGPSWeak() {
        if gpsWeakSince == nil { gpsWeakSince = Date() }
    }

    /// D+ with a 3 m hysteresis so GPS altitude noise doesn't add up.
    private func updateGain(_ alt: Double) {
        guard let anchor = altitudeAnchor else {
            altitudeAnchor = alt
            return
        }
        if alt - anchor >= 3 {
            elevationGain += alt - anchor
            altitudeAnchor = alt
        } else if anchor - alt >= 3 {
            altitudeAnchor = alt
        }
    }

    private func checkRoute(_ loc: CLLocation) {
        guard let line = routeLine else { return }
        let m = line.match(loc.coordinate, previousProgress: progressMeters)
        distanceFromRoute = m.distance
        if m.distance <= Self.offRouteThreshold {
            progressMeters = m.along
            if phase == .recording { hasBeenOnRoute = true }
        }
        isInMissingSection = m.distance > Self.offRouteThreshold && line.isInMissingSection(loc.coordinate)
        guard phase == .recording else { return }
        if isInMissingSection {
            // The trail is not on the map here: no way to tell if they left it.
            isOffRoute = false
        } else if !isOffRoute {
            if hasBeenOnRoute && m.distance > Self.offRouteThreshold && loc.horizontalAccuracy <= 40 {
                isOffRoute = true
                alertOffRoute(distance: m.distance)
            }
        } else if m.distance < Self.backOnRouteThreshold {
            isOffRoute = false
        } else if let last = lastOffRouteAlert, Date().timeIntervalSince(last) > 120 {
            alertOffRoute(distance: m.distance)
        }
    }

    private func alertOffRoute(distance: Double) {
        lastOffRouteAlert = Date()
        // Vibrates in the foreground and with the screen locked.
        AudioServicesPlayAlertSound(SystemSoundID(kSystemSoundID_Vibrate))
        // For the locked screen or another app in front.
        let content = UNMutableNotificationContent()
        content.title = "Ai ieșit de pe traseu"
        content.body = "Ești la aproximativ \(Int(distance.rounded())) m de \(activeRoute?.name ?? "traseu"). Verifică marcajul și harta."
        content.sound = .default
        let request = UNNotificationRequest(identifier: "alpora.offroute", content: content, trigger: nil)
        UNUserNotificationCenter.current().add(request) { _ in }
    }

    // MARK: CLLocationManagerDelegate

    func locationManagerDidChangeAuthorization(_ manager: CLLocationManager) {
        authorization = manager.authorizationStatus
        NSLog("PROBA drepturi %d precizie %d", manager.authorizationStatus.rawValue, manager.accuracyAuthorization.rawValue)
        if manager.accuracyAuthorization == .fullAccuracy {
            needsPreciseLocation = false
        } else if phase == .recording {
            needsPreciseLocation = true
        }
        guard pendingStart else { return }
        switch manager.authorizationStatus {
        case .authorizedWhenInUse, .authorizedAlways:
            pendingStart = false
            beginRecordingIfPrecise()
        case .denied, .restricted:
            pendingStart = false
            permissionDenied = true
        default:
            break
        }
    }

    func locationManager(_ manager: CLLocationManager, didUpdateLocations locations: [CLLocation]) {
        for loc in locations { process(loc) }
    }

    func locationManager(_ manager: CLLocationManager, didFailWithError error: Error) {
        NSLog("PROBA eroare %@", String(describing: error))
        if phase == .recording { markGPSWeak() }
    }
}

enum TrackingFormat {
    static func clock(_ t: TimeInterval) -> String {
        let s = Int(t)
        let h = s / 3600, m = (s % 3600) / 60, sec = s % 60
        return h > 0 ? String(format: "%d:%02d:%02d", h, m, sec) : String(format: "%02d:%02d", m, sec)
    }

    static func distance(_ meters: Double) -> String {
        meters < 1000 ? "\(Int(meters.rounded())) m" : Format.km(meters / 1000)
    }
}
