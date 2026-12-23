import Foundation
import CoreLocation
import Observation
import Supabase
import UIKit
import UserNotifications

/// The one location manager of the Emergency / Live-share module.
///
/// * While an emergency screen is visible it delivers the current position
///   (`beginViewing()` / `endViewing()`), foreground only.
/// * While an emergency share and/or a friends live share is active it keeps
///   running in the background (UIBackgroundModes = location, blue indicator
///   shown) and uploads the position with `update_emergency_share_location`
///   and/or `update_shared_location` every ~30 s, or sooner after a 50 m move.
///
/// With "Când folosești aplicația" permission background updates keep going as
/// long as the app stays open in the background, because they are started from
/// the foreground with `allowsBackgroundLocationUpdates = true`.
///
/// Nothing here can promise tracking after the user closes the app from the app
/// switcher. The active share is saved on the phone and sending restarts as soon as
/// the app runs again: opened by the user, or relaunched by iOS (not guaranteed, see
/// `reconfigure()`). Until then a local notification tells the user it stopped.
@MainActor
@Observable
final class EmergencyLocationManager: NSObject, CLLocationManagerDelegate {
    static let shared = EmergencyLocationManager()

    /// Latest fix (nil until the first one arrives).
    private(set) var location: CLLocation?
    private(set) var authorizationStatus: CLAuthorizationStatus = .notDetermined
    private(set) var accuracyAuthorization: CLAccuracyAuthorization = .fullAccuracy
    /// Last upload problem, in Romanian (nil when the last upload worked).
    private(set) var uploadError: String?
    /// False when the "Alpora nu mai rulează" notification could not be shown.
    private(set) var notificationsAllowed = true

    /// Active emergency share being fed, if any.
    var emergencyShareId: UUID? { share(.emergency)?.id }
    /// Active friends live share being fed, if any.
    var liveShareId: UUID? { share(.live)?.id }
    var lastEmergencyUpload: Date? { uploads[.emergency]?.lastSuccess }
    var lastLiveUpload: Date? { uploads[.live]?.lastSuccess }

    var isAuthorized: Bool {
        authorizationStatus == .authorizedWhenInUse || authorizationStatus == .authorizedAlways
    }
    var isDenied: Bool {
        authorizationStatus == .denied || authorizationStatus == .restricted
    }
    /// "Locație precisă" is off: positions can be kilometres wrong.
    var isReducedAccuracy: Bool { isAuthorized && accuracyAuthorization == .reducedAccuracy }
    var isSharing: Bool { !record.active.isEmpty }

    /// Minimum time between two uploads, and the movement that allows an earlier one.
    private let uploadInterval: TimeInterval = 30
    private let earlyUploadInterval: TimeInterval = 10
    private let earlyUploadDistance: CLLocationDistance = 50
    /// Wait after a failed upload, and how long one upload may take.
    private let retryInterval: TimeInterval = 8
    private let uploadTimeout: TimeInterval = 15
    /// Older fixes are cached ones: shown on screen, never sent as the current position.
    private let maxFixAge: TimeInterval = 60
    /// How often the server is asked if the share is still active.
    private let reconcileInterval: TimeInterval = 5 * 60

    private let manager = CLLocationManager()
    /// Mirror of the file in `EmergencyShareStore`; change it only through `updateRecord`.
    private var record = EmergencyShareRecord()
    private var uploads: [EmergencyShareKind: EmergencyUploadState] = [:]
    @ObservationIgnored private var viewers = 0
    /// Shares stopped since the app started: a late server answer must not revive them.
    @ObservationIgnored private var stoppedIds: Set<UUID> = []
    @ObservationIgnored private var lastReconcile = Date.distantPast
    @ObservationIgnored private var lastWatchdog = Date.distantPast
    @ObservationIgnored private var askedFullAccuracy = false

    override init() {
        super.init()
        authorizationStatus = manager.authorizationStatus
        accuracyAuthorization = manager.accuracyAuthorization
        manager.desiredAccuracy = kCLLocationAccuracyBest
        manager.activityType = .fitness
        manager.pausesLocationUpdatesAutomatically = false
        // Before the delegate is set: Core Location calls it right after creation, and
        // without the saved share that call would switch monitoring off.
        restoreSavedShares()
        manager.delegate = self
        if isSharing { reconfigure() }
        ConnectivityMonitor.shared.onReconnect { [weak self] in self?.connectionReturned() }
    }

    // MARK: Position and permission

    /// Call from `onAppear` of a screen that shows the current position.
    func beginViewing() {
        viewers += 1
        reconfigure()
        requestFullAccuracyIfNeeded()
        Task { await refreshNotificationStatus() }
    }

    /// Call from `onDisappear` of the same screen.
    func endViewing() {
        viewers = max(0, viewers - 1)
        reconfigure()
    }

    func requestAuthorization() {
        if authorizationStatus == .notDetermined {
            manager.requestWhenInUseAuthorization()
        }
    }

    /// Asks for permission if needed and waits for the answer. True when location is allowed.
    func requestAuthorizationAndWait() async -> Bool {
        requestAuthorization()
        while authorizationStatus == .notDetermined && !Task.isCancelled {
            try? await Task.sleep(nanoseconds: 300_000_000)
        }
        return isAuthorized
    }

    /// The "Alpora nu mai rulează" notification needs permission.
    func requestNotificationPermission() async {
        await PushRegistration.shared.requestPermission()
        await refreshNotificationStatus()
    }

    func refreshNotificationStatus() async {
        let settings = await UNUserNotificationCenter.current().notificationSettings()
        notificationsAllowed = settings.authorizationStatus != .denied && settings.authorizationStatus != .notDetermined
    }

    /// Temporary precise location, for people who turned "Locație precisă" off.
    /// The key must exist in NSLocationTemporaryUsageDescriptionDictionary.
    private func requestFullAccuracyIfNeeded() {
        guard isReducedAccuracy, viewers > 0, !askedFullAccuracy,
              UIApplication.shared.applicationState == .active else { return }
        askedFullAccuracy = true
        manager.requestTemporaryFullAccuracyAuthorization(withPurposeKey: "SOS") { _ in }
    }

    // MARK: Shares

    func share(_ kind: EmergencyShareKind) -> EmergencyStoredShare? {
        record.active.first { $0.kind == kind }
    }

    /// True for a share the user stopped here, even if the server still calls it active.
    func isStopped(_ id: UUID) -> Bool {
        stoppedIds.contains(id) || record.pendingStops.contains { $0.id == id }
    }

    /// True while a stop of this user still waits for signal.
    func hasPendingStop(_ kind: EmergencyShareKind, userId: UUID?) -> Bool {
        record.pendingStops.contains { $0.kind == kind && $0.userId == userId }
    }

    /// Starts (or keeps) sending positions to a share that is active on the server.
    func startUploads(_ kind: EmergencyShareKind, shareId: UUID, startedAt: Date?) {
        guard share(kind)?.id != shareId, !isStopped(shareId),
              let userId = supabase.auth.currentUser?.id else { return }
        let new = EmergencyStoredShare(kind: kind, id: shareId, userId: userId, startedAt: startedAt ?? Date())
        updateRecord {
            $0.active.removeAll { $0.kind == kind }
            $0.active.append(new)
        }
        uploads[kind] = EmergencyUploadState()
        reconfigure()
        postponeWatchdog()
        if let location { process(location) }
    }

    /// Stops sending on the phone. With `tellServer`, the server stop is queued on the
    /// phone first, so it is not lost without signal.
    func stopUploads(_ kind: EmergencyShareKind, tellServer: Bool) {
        guard let old = share(kind) else { return }
        stoppedIds.insert(old.id)
        updateRecord {
            $0.active.removeAll { $0.kind == kind }
            if tellServer { $0.pendingStops.append(EmergencyPendingStop(old, requestedAt: Date())) }
        }
        uploads[kind]?.task?.cancel()
        uploads[kind] = nil
        if uploads.isEmpty { uploadError = nil }
        if !isSharing {
            EmergencyAlerts.cancelWatchdog()
            lastWatchdog = .distantPast
        }
        reconfigure()
    }

    /// The user's own stop: at once on the phone, then on the server (waits a few seconds
    /// at most). False when the server does not know yet; it is retried automatically.
    func stopShare(_ kind: EmergencyShareKind, id: UUID) async -> Bool {
        if share(kind)?.id == id {
            stopUploads(kind, tellServer: true)
        } else if !isStopped(id), let userId = supabase.auth.currentUser?.id {
            stoppedIds.insert(id)
            updateRecord { $0.pendingStops.append(EmergencyPendingStop(kind: kind, id: id, userId: userId, requestedAt: Date())) }
        }
        guard let stop = record.pendingStops.first(where: { $0.id == id }) else { return true }
        await waitAtMost(8) { await self.sendToServer(stop) }
        return !record.pendingStops.contains { $0.id == id }
    }

    /// For sign-out: stops both shares while the session is still valid.
    /// False when an SOS stop could not reach the server.
    func stopAllShares() async -> Bool {
        let active = record.active
        for share in active { stopUploads(share.kind, tellServer: true) }
        let stops = record.pendingStops.filter { stop in active.contains { $0.id == stop.id } }
        guard !stops.isEmpty else { return true }
        await waitAtMost(5) {
            for stop in stops { await self.sendToServer(stop) }
        }
        return !record.pendingStops.contains { stop in
            stop.kind == .emergency && active.contains { $0.id == stop.id }
        }
    }

    /// The session ended without the user signing out here (revoked, another account):
    /// uploads would only fail from now on, so stop and say it.
    func sessionEnded() {
        for share in record.active {
            stopUploads(share.kind, tellServer: true)
            EmergencyAlerts.notifyStopped(share.kind, reason: "Nu mai ești autentificat în Alpora, așa că locația nu se mai trimite.")
        }
    }

    // MARK: Resume and sync with the server

    /// Continues shares saved on the phone. Safe to call at every start, with or without
    /// signal: only a successful "no active share" answer stops a local share.
    func resumeActiveSessions() async {
        await BackgroundActivity.run("alpora.emergency.sync") {
            await self.sendPendingStops()
            await self.reconcile()
        }
    }

    /// Call when the app comes to the foreground.
    func appBecameActive() {
        stopExpiredShares()
        reconfigure()
        Task {
            await refreshNotificationStatus()
            await resumeActiveSessions()
        }
    }

    private func reconcile() async {
        lastReconcile = Date()
        guard let userId = supabase.auth.currentUser?.id else {
            // Before the first unlock after a restart the session cannot be read yet:
            // keep going, AppDelegate calls again once the phone is unlocked.
            if UIApplication.shared.isProtectedDataAvailable { sessionEnded() }
            return
        }
        for share in record.active where share.userId != userId {
            stopUploads(share.kind, tellServer: true)
        }

        let emergencyBefore = emergencyShareId
        do {
            let active = try await EmergencyService.activeShare()
            serverAnswered(.emergency, id: active?.id, startedAt: active?.startedAt, localBefore: emergencyBefore)
        } catch {
            print("[Emergency] share check failed, still sharing: \(error)")
        }
        let liveBefore = liveShareId
        do {
            let mine = try await LiveShareService.myActiveShare()
            serverAnswered(.live, id: mine?.id, startedAt: mine?.startedAt, localBefore: liveBefore)
        } catch {
            print("[Emergency] live share check failed, still sharing: \(error)")
        }
    }

    /// `localBefore` = the local share when the question was sent. If it changed in the
    /// meantime (just started or stopped), the answer is out of date and is ignored.
    func serverAnswered(_ kind: EmergencyShareKind, id: UUID?, startedAt: Date?, localBefore: UUID?) {
        guard share(kind)?.id == localBefore else { return }
        if let id, !isStopped(id) {
            startUploads(kind, shareId: id, startedAt: startedAt)
        } else if localBefore != nil {
            stopUploads(kind, tellServer: false)
        }
    }

    private func sendPendingStops() async {
        // The server ends every share after 12 h at most, so older stops are pointless.
        let cutoff = Date().addingTimeInterval(-24 * 3600)
        if record.pendingStops.contains(where: { $0.requestedAt < cutoff }) {
            updateRecord { $0.pendingStops.removeAll { $0.requestedAt < cutoff } }
        }
        for stop in record.pendingStops where stop.userId == supabase.auth.currentUser?.id {
            await sendToServer(stop)
        }
    }

    /// Repeating a stop is harmless on the server.
    private func sendToServer(_ stop: EmergencyPendingStop) async {
        await BackgroundActivity.run("alpora.emergency.stop") {
            do {
                switch stop.kind {
                case .emergency: try await EmergencyService.stopShare(id: stop.id)
                case .live: try await LiveShareService.stop(shareId: stop.id)
                }
                self.updateRecord { $0.pendingStops.removeAll { $0.id == stop.id } }
            } catch {
                print("[Emergency] stop not sent, will retry: \(error)")
            }
        }
    }

    private func connectionReturned() {
        for kind in EmergencyShareKind.allCases { uploads[kind]?.allowRetryNow() }
        if let location { process(location) }
        if !record.isEmpty { Task { await resumeActiveSessions() } }
    }

    private func restoreSavedShares() {
        record = EmergencyShareStore.load()
        for share in record.active { uploads[share.kind] = EmergencyUploadState() }
        stopExpiredShares()
        if let userId = supabase.auth.currentUser?.id {
            for share in record.active where share.userId != userId {
                stopUploads(share.kind, tellServer: true)
            }
        }
    }

    /// The promised automatic stop (12 h / 6 h), checked on the phone so it works offline.
    private func stopExpiredShares() {
        let expired = record.active.filter { $0.isExpired() }
        guard !expired.isEmpty else { return }
        for share in expired {
            stopUploads(share.kind, tellServer: true)
            EmergencyAlerts.notifyStopped(share.kind, reason: share.kind == .emergency
                ? "S-a oprit automat după 12 ore. Dacă mai ai nevoie de ea, pornește-o din nou."
                : "S-a oprit automat după 6 ore. O poți porni din nou din Alpora.")
        }
        Task { await sendPendingStops() }
    }

    private func updateRecord(_ change: (inout EmergencyShareRecord) -> Void) {
        change(&record)
        EmergencyShareStore.save(record)
    }

    // MARK: Location updates

    private func reconfigure() {
        let wantsUpdates = isSharing || viewers > 0
        guard wantsUpdates else {
            manager.stopUpdatingLocation()
            stopSignificantChanges()
            manager.allowsBackgroundLocationUpdates = false
            return
        }
        if authorizationStatus == .notDetermined {
            manager.requestWhenInUseAuthorization()
            return
        }
        guard isAuthorized else {
            manager.stopUpdatingLocation()
            return
        }
        if isSharing {
            // Needs UIBackgroundModes = location (set in project.yml).
            manager.allowsBackgroundLocationUpdates = true
            manager.showsBackgroundLocationIndicator = true
            // No distance filter: keeps fixes coming while standing still, so the
            // 30 s heartbeat continues and contacts don't see "Offline".
            manager.distanceFilter = kCLDistanceFilterNone
            manager.pausesLocationUpdatesAutomatically = false
            // A second chance, not a guarantee: if iOS ends the app, a move of about
            // 500 m may relaunch it in the background. That needs "Întotdeauna" and
            // Background App Refresh, and may not happen after a swipe-away.
            manager.startMonitoringSignificantLocationChanges()
            if authorizationStatus == .authorizedWhenInUse {
                manager.requestAlwaysAuthorization()
            }
        } else {
            stopSignificantChanges()
            manager.allowsBackgroundLocationUpdates = false
            manager.distanceFilter = 5
        }
        manager.startUpdatingLocation()
    }

    /// A track recording relies on the same wake-ups: leave them on then
    /// (`TrackingManager` does the same for a running share).
    private func stopSignificantChanges() {
        if !TrackingManager.shared.isActive { manager.stopMonitoringSignificantLocationChanges() }
    }

    private func handle(_ loc: CLLocation) {
        guard loc.horizontalAccuracy >= 0 else { return }
        if let current = location, current.timestamp > loc.timestamp {
            // Fixes can arrive out of order; never replace a newer one.
            guard current.timestamp > Date().addingTimeInterval(5) else { return }
            // The last fix is "in the future": the phone's clock was set back. Forget the
            // old times, or nothing would be sent until the clock catches up.
            for kind in EmergencyShareKind.allCases { uploads[kind]?.allowRetryNow() }
            lastWatchdog = .distantPast
            lastReconcile = .distantPast
        }
        location = loc
        guard isSharing else { return }
        stopExpiredShares()
        postponeWatchdog()
        process(loc)
        if Date().timeIntervalSince(lastReconcile) >= reconcileInterval {
            lastReconcile = Date()
            Task { await resumeActiveSessions() }
        }
    }

    /// Any fix proves the app is alive, even without signal, so it postpones the
    /// "Alpora nu mai rulează" notification (at most once a minute).
    private func postponeWatchdog() {
        guard isSharing, Date().timeIntervalSince(lastWatchdog) >= 60 else { return }
        lastWatchdog = Date()
        EmergencyAlerts.postponeWatchdog(emergency: emergencyShareId != nil)
    }

    // MARK: Uploads

    private func process(_ loc: CLLocation) {
        guard Date().timeIntervalSince(loc.timestamp) <= maxFixAge else { return }
        for share in record.active { uploadIfDue(share, loc) }
    }

    private func uploadIfDue(_ share: EmergencyStoredShare, _ loc: CLLocation) {
        guard var state = uploads[share.kind] else { return }
        let now = Date()
        if let started = state.attemptStarted {
            // 15 s, then 30, 45, 60: on a very slow connection a fixed limit could cancel
            // every try just before it succeeds.
            guard now.timeIntervalSince(started) >= uploadTimeout * Double(min(state.timeouts, 3) + 1) else { return }
            // Hanging on weak signal: give up on it and try again with the newest fix.
            state.timeouts += 1
            state.allowRetryNow()
        }
        guard now >= state.retryAfter, shouldUpload(loc, since: state.mark) else {
            uploads[share.kind] = state
            return
        }
        state.attempt += 1
        state.attemptStarted = now
        state.mark = EmergencyUploadMark(date: now, location: loc)
        let attempt = state.attempt
        let lat = loc.coordinate.latitude, lng = loc.coordinate.longitude
        let elevation = loc.verticalAccuracy > 0 ? loc.altitude : nil
        state.task = Task {
            do {
                switch share.kind {
                case .emergency:
                    try await EmergencyService.updateLocation(shareId: share.id, latitude: lat, longitude: lng, elevation: elevation)
                case .live:
                    try await LiveShareService.updateLocation(shareId: share.id, latitude: lat, longitude: lng, elevation: elevation)
                }
                self.uploadFinished(share, attempt: attempt, error: nil)
            } catch {
                self.uploadFinished(share, attempt: attempt, error: error)
            }
        }
        uploads[share.kind] = state
    }

    private func uploadFinished(_ share: EmergencyStoredShare, attempt: Int, error: Error?) {
        // Late answer of an attempt we gave up on, or of a share that was stopped.
        guard self.share(share.kind)?.id == share.id, var state = uploads[share.kind],
              state.attempt == attempt, state.attemptStarted != nil else { return }
        state.attemptStarted = nil
        state.task = nil
        state.timeouts = 0
        if let error {
            state.mark = nil
            state.retryAfter = Date().addingTimeInterval(retryInterval)
            uploadError = EmergencyErrorText.message(error, fallback: "Locația nu a putut fi trimisă. Reîncercăm automat.")
        } else {
            state.lastSuccess = Date()
            uploadError = nil
        }
        uploads[share.kind] = state
    }

    private func shouldUpload(_ loc: CLLocation, since mark: EmergencyUploadMark?) -> Bool {
        guard let mark else { return true }
        let elapsed = Date().timeIntervalSince(mark.date)
        // Very poor fixes (e.g. cell-tower only) are sent only as a heartbeat.
        if loc.horizontalAccuracy > 500 { return elapsed >= uploadInterval * 2 }
        if elapsed >= uploadInterval { return true }
        return elapsed >= earlyUploadInterval && loc.distance(from: mark.location) >= earlyUploadDistance
    }

    // MARK: CLLocationManagerDelegate

    nonisolated func locationManager(_ manager: CLLocationManager, didUpdateLocations locations: [CLLocation]) {
        guard let last = locations.last else { return }
        NSLog("PROBA sos ha=%.1f varsta=%.1f", last.horizontalAccuracy, -last.timestamp.timeIntervalSinceNow)
        Task { @MainActor [weak self] in
            self?.handle(last)
        }
    }

    /// Also called when "Locație precisă" changes.
    nonisolated func locationManagerDidChangeAuthorization(_ manager: CLLocationManager) {
        let status = manager.authorizationStatus
        let accuracy = manager.accuracyAuthorization
        Task { @MainActor [weak self] in
            guard let self else { return }
            self.authorizationStatus = status
            self.accuracyAuthorization = accuracy
            self.reconfigure()
            self.requestFullAccuracyIfNeeded()
        }
    }

    nonisolated func locationManager(_ manager: CLLocationManager, didFailWithError error: Error) {
        // locationUnknown is transient (no GPS signal yet); the manager keeps trying on its own.
        guard (error as? CLError)?.code == .locationUnknown else { return }
        Task { @MainActor [weak self] in self?.postponeWatchdog() }
    }
}

private struct EmergencyUploadMark {
    let date: Date
    let location: CLLocation
}

/// Upload progress of one share.
private struct EmergencyUploadState {
    var lastSuccess: Date?
    /// Last position sent (or being sent); nil means "send the next one".
    var mark: EmergencyUploadMark?
    /// Grows with every try, so an old answer can be told apart from the current one.
    var attempt = 0
    /// Set while a request is running.
    var attemptStarted: Date?
    /// Tries in a row given up because they took too long.
    var timeouts = 0
    var retryAfter = Date.distantPast
    var task: Task<Void, Never>?

    /// Drops the running request, if any, and lets the next fix be sent immediately.
    mutating func allowRetryNow() {
        task?.cancel()
        task = nil
        attemptStarted = nil
        mark = nil
        retryAfter = .distantPast
    }
}

extension EmergencyPendingStop {
    init(_ share: EmergencyStoredShare, requestedAt: Date) {
        self.init(kind: share.kind, id: share.id, userId: share.userId, requestedAt: requestedAt)
    }
}
