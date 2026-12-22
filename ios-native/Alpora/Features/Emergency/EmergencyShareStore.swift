import Foundation
import UserNotifications

/// The two kinds of live location the phone can send.
enum EmergencyShareKind: String, Codable, CaseIterable {
    /// SOS link for the emergency contacts.
    case emergency
    /// Live location for chosen friends.
    case live

    /// Same limits as on the server: 12 h for SOS, 6 h for friends.
    var maxAge: TimeInterval { self == .emergency ? 12 * 3600 : 6 * 3600 }
}

/// A share this phone is feeding with positions.
struct EmergencyStoredShare: Codable, Equatable {
    let kind: EmergencyShareKind
    let id: UUID
    let userId: UUID
    let startedAt: Date

    func isExpired(now: Date = Date()) -> Bool {
        now.timeIntervalSince(startedAt) >= kind.maxAge
    }
}

/// A share stopped on the phone whose stop has not reached the server yet.
struct EmergencyPendingStop: Codable, Equatable {
    let kind: EmergencyShareKind
    let id: UUID
    let userId: UUID
    let requestedAt: Date
}

/// Saved on the phone so sharing survives a relaunch without signal.
struct EmergencyShareRecord: Codable, Equatable {
    var active: [EmergencyStoredShare] = []
    var pendingStops: [EmergencyPendingStop] = []

    var isEmpty: Bool { active.isEmpty && pendingStops.isEmpty }
}

/// A small file, not UserDefaults: it has no file protection, so it can be read even
/// if iOS launches the app after a restart, before the phone is first unlocked.
/// It holds only ids and dates, never positions or the public link.
enum EmergencyShareStore {
    private static let url = URL.applicationSupportDirectory.appending(path: "emergency-shares.json")

    static func load() -> EmergencyShareRecord {
        guard let data = try? Data(contentsOf: url),
              let record = try? JSONDecoder().decode(EmergencyShareRecord.self, from: data) else {
            return EmergencyShareRecord()
        }
        return record
    }

    static func save(_ record: EmergencyShareRecord) {
        do {
            try FileManager.default.createDirectory(at: .applicationSupportDirectory, withIntermediateDirectories: true)
            let data = try JSONEncoder().encode(record)
            try data.write(to: url, options: [.atomic, .noFileProtection])
        } catch {
            print("[Emergency] could not save the active share: \(error)")
        }
    }
}

/// Local notifications about the location sharing itself.
enum EmergencyAlerts {
    static let watchdogId = "alpora.emergency.watchdog"
    /// How long the app must be silent before iOS shows the notification.
    static let watchdogDelay: TimeInterval = 10 * 60

    /// Schedules "Alpora nu mai rulează" 10 minutes ahead, replacing the previous one.
    /// Called while positions keep coming, so it is only shown if the app stops running.
    static func postponeWatchdog(emergency: Bool) {
        let trigger = UNTimeIntervalNotificationTrigger(timeInterval: watchdogDelay, repeats: false)
        send(id: watchdogId,
             title: "Alpora nu mai rulează",
             body: "Deschide aplicația ca să continue trimiterea locației.",
             url: emergency ? "/sos" : "/dashboard",
             trigger: trigger)
    }

    static func cancelWatchdog() {
        let center = UNUserNotificationCenter.current()
        center.removePendingNotificationRequests(withIdentifiers: [watchdogId])
        center.removeDeliveredNotifications(withIdentifiers: [watchdogId])
    }

    /// Shown right away, when sharing ends without the user stopping it.
    static func notifyStopped(_ kind: EmergencyShareKind, reason: String) {
        send(id: "alpora.emergency.stopped.\(kind.rawValue)",
             title: kind == .emergency ? "Locația de urgență s-a oprit" : "Locația live s-a oprit",
             body: reason,
             url: kind == .emergency ? "/sos" : "/dashboard",
             trigger: nil)
    }

    private static func send(id: String, title: String, body: String, url: String, trigger: UNNotificationTrigger?) {
        let content = UNMutableNotificationContent()
        content.title = title
        content.body = body
        content.sound = .default
        content.userInfo = ["url": url]
        UNUserNotificationCenter.current().add(UNNotificationRequest(identifier: id, content: content, trigger: trigger)) { _ in }
    }
}
