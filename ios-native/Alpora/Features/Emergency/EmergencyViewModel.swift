import Foundation
import Observation

/// State of the emergency screen: contacts, the active emergency share and its track.
@MainActor
@Observable
final class EmergencyViewModel {
    var contacts: [EmergencyContact] = []
    var contactsLoaded = false
    var active: EmergencyActiveShare?
    var track: [EmergencyTrackPoint] = []
    var didLoadShare = false
    var isStarting = false
    var isStopping = false
    var errorText: String?
    /// Optional "unde ești" label sent with start_emergency_share.
    var label = ""
    /// True right after a successful start (shows the "contacts were notified" note).
    var justStarted = false

    private var locator: EmergencyLocationManager { .shared }

    var contactPhones: [String] {
        contacts.map(\.phone).filter { !$0.trimmingCharacters(in: .whitespaces).isEmpty }
    }

    func load(signedIn: Bool) async {
        guard signedIn else {
            contacts = []
            contactsLoaded = false
            didLoadShare = false
            active = nil
            track = []
            // Sharing itself is stopped by AppState on sign-out, not here: at launch
            // the session may simply not be loaded yet.
            return
        }
        let before = active?.id
        let localBefore = locator.emergencyShareId
        async let contactsTask = EmergencyService.fetchContacts()
        async let shareTask = EmergencyService.activeShare()
        do {
            contacts = try await contactsTask
            contactsLoaded = true
            errorText = nil
        } catch {
            if !contactsLoaded {
                errorText = EmergencyErrorText.message(error, fallback: "Nu am putut încărca contactele de urgență.")
            }
        }
        do {
            serverAnswered(try await shareTask, before: before, localBefore: localBefore)
            didLoadShare = true
        } catch {
            didLoadShare = true
        }
        if active != nil { await refreshTrack() }
    }

    /// Polls the server copy (last update, distance, elevation) and the plotted track.
    func refreshActive() async {
        if let active, locator.isStopped(active.id) { clear() }
        let before = active?.id
        let localBefore = locator.emergencyShareId
        guard before != nil || localBefore != nil else { return }
        do {
            serverAnswered(try await EmergencyService.activeShare(), before: before, localBefore: localBefore)
        } catch {
            // Keep the last known state when offline.
        }
        await refreshTrack()
    }

    func start() async {
        guard !isStarting else { return }
        isStarting = true
        errorText = nil
        defer { isStarting = false }
        let trimmed = label.trimmingCharacters(in: .whitespacesAndNewlines)
        do {
            let row = try await EmergencyService.startShare(label: trimmed.isEmpty ? nil : trimmed)
            let fresh = EmergencyActiveShare(
                id: row.id,
                label: trimmed.isEmpty ? nil : trimmed,
                publicToken: row.publicToken,
                startedAt: Date(),
                lastUpdatedAt: nil,
                distanceKm: 0,
                lastElevationM: nil
            )
            track = []
            active = fresh
            locator.startUploads(.emergency, shareId: fresh.id, startedAt: fresh.startedAt)
            justStarted = true
            Task { await locator.requestNotificationPermission() }
        } catch {
            errorText = EmergencyErrorText.message(error, fallback: "Nu am putut porni locația de urgență.")
        }
    }

    /// Works without signal too: the phone stops at once and the server stop is retried
    /// later (`EmergencyLocationManager.hasPendingStop` drives the note on the screen).
    func stop() async {
        guard let id = active?.id ?? locator.emergencyShareId, !isStopping else { return }
        isStopping = true
        defer { isStopping = false }
        _ = await locator.stopShare(.emergency, id: id)
        clear()
        label = ""
    }

    /// `before` / `localBefore` = what was active when the question was sent. An answer
    /// that arrives after a start or a stop is out of date and is ignored.
    private func serverAnswered(_ share: EmergencyActiveShare?, before: UUID?, localBefore: UUID?) {
        guard active?.id == before else { return }
        locator.serverAnswered(.emergency, id: share?.id, startedAt: share?.startedAt, localBefore: localBefore)
        if let share, !locator.isStopped(share.id) {
            active = share
        } else {
            clear()
        }
    }

    private func clear() {
        active = nil
        track = []
        justStarted = false
    }

    private func refreshTrack() async {
        guard let id = active?.id else { return }
        if let points = try? await EmergencyService.track(shareId: id) {
            track = points
        }
    }
}
