import SwiftUI

// MARK: - Summary

/// The one row of `admin_dashboard_stats()` (only the numbers shown in the app).
struct AdminStats: Decodable {
    var totalUsers: Int
    var newUsers7d: Int
    var activeUsers7d: Int
    var totalExpeditions: Int

    /// Explicit names: the automatic snake_case conversion is not reliable for "_7d".
    /// Decode with a plain `JSONDecoder`, not with `AlporaJSON.decoder`.
    enum CodingKeys: String, CodingKey {
        case totalUsers = "total_users"
        case newUsers7d = "new_users_7d"
        case activeUsers7d = "active_users_7d"
        case totalExpeditions = "total_expeditions"
    }
}

// MARK: - Feedback and reports

/// One row of `public.platform_feedback`.
struct AdminFeedback: Decodable {
    let id: UUID
    let userId: UUID
    let category: String
    let rating: Int?
    let message: String
    let status: String
    let createdAt: Date

    static let columns = "id,user_id,category,rating,message,status,created_at"
}

struct AdminFeedbackItem: Identifiable {
    let feedback: AdminFeedback
    let authorName: String
    let report: AdminReport?

    var id: UUID { feedback.id }
    var isOpen: Bool { feedback.status == "open" }

    var categoryLabel: String {
        if report != nil { return "Raportare" }
        switch feedback.category {
        case "idea": return "Idee"
        case "bug": return "Problemă"
        case "compliment": return "Compliment"
        default: return "Altceva"
        }
    }

    var categoryImage: String {
        if report != nil { return "flag.fill" }
        switch feedback.category {
        case "idea": return "lightbulb.fill"
        case "bug": return "ladybug.fill"
        case "compliment": return "heart.fill"
        default: return "text.bubble.fill"
        }
    }

    var categoryColor: Color { report == nil ? Brand.primary : Brand.danger }
}

/// A content report. The server function `report_content` saves it as feedback, as text:
/// "Raportare: expediția „X” (link), organizator Y (link)\nMotiv: …" or
/// "Raportare: postarea „text” (link), autor Y (link)\nMotiv: …" (also "comentariul", or
/// "fără text" for a post with photos only), or
/// "Raportare: profilul Y (link)\nMotiv: …".
struct AdminReport {
    let subject: String
    let reason: String
    let reportedUserId: UUID?
    let expeditionId: UUID?
    /// The reported post, or the one with the reported comment.
    let postId: UUID?
    let commentId: UUID?

    init?(_ feedback: AdminFeedback) {
        let prefix = "Raportare: "
        guard feedback.category == "other", feedback.rating == nil, feedback.message.hasPrefix(prefix) else { return nil }
        let parts = String(feedback.message.dropFirst(prefix.count)).components(separatedBy: "\nMotiv: ")
        guard parts.count >= 2 else { return nil }
        let text = parts[0].replacingOccurrences(
            of: " \\(https://alpora\\.ro/(community|community/posts|expeditions)/[0-9A-Fa-f-]{36}(#comentariu-[0-9A-Fa-f-]{36})?\\)",
            with: "", options: .regularExpression)
        subject = text.prefix(1).uppercased() + String(text.dropFirst())
        reason = parts.dropFirst().joined(separator: "\nMotiv: ")
        reportedUserId = Self.onlyId(in: feedback.message, after: "https://alpora.ro/community/")
        // A link written in the reason of a profile report is not the reported expedition.
        expeditionId = parts[0].hasPrefix("expediția „")
            ? Self.onlyId(in: feedback.message, after: "https://alpora.ro/expeditions/")
            : nil
        // The server takes the links out of the quoted text, so the first one is always ours.
        let isComment = parts[0].hasPrefix("comentariul ")
        let link = isComment || parts[0].hasPrefix("postarea ")
            ? parts[0].components(separatedBy: "https://alpora.ro/community/posts/").dropFirst().first
            : nil
        let post = link.flatMap { UUID(uuidString: String($0.prefix(36))) }
        let comment = isComment ? link.flatMap { Self.onlyId(in: String($0.prefix(84)), after: "#comentariu-") } : nil
        // Without the comment, the post alone would look like the reported content.
        postId = isComment && comment == nil ? nil : post
        commentId = comment
    }

    /// Names, titles and reasons are written by members and could hold a link to somebody
    /// else. With more than one id in the text, none of them is offered as a shortcut.
    private static func onlyId(in text: String, after link: String) -> UUID? {
        let ids = Set(text.components(separatedBy: link).dropFirst().compactMap { UUID(uuidString: String($0.prefix(36))) })
        return ids.count == 1 ? ids.first : nil
    }
}

// MARK: - Users

/// `profiles.suspension_status`.
enum AdminSuspension: String, Decodable {
    case active, suspended
    case suspendedPlus = "suspended_plus"

    var label: String {
        switch self {
        case .active: return "Activ"
        case .suspended: return "Suspendat"
        case .suspendedPlus: return "Suspendat total"
        }
    }
}

struct AdminUser: Decodable, Identifiable {
    let userId: UUID
    var fullName: String?
    var avatarUrl: String?
    var city: String?
    var county: String?
    var verified: Bool?
    var guideVerified: Bool?
    var proActive: Bool?
    var suspensionStatus: AdminSuspension?
    var createdAt: Date?
    var lastActiveAt: Date?
    var deletedAt: Date?

    static let columns = "user_id,full_name,avatar_url,city,county,verified,guide_verified,pro_active,suspension_status,created_at,last_active_at,deleted_at"

    var id: UUID { userId }
    var isDeleted: Bool { deletedAt != nil }
    var suspension: AdminSuspension { suspensionStatus ?? .active }
    var displayName: String {
        let name = fullName?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        return name.isEmpty ? "Membru Alpora" : name
    }
    var placeLabel: String? {
        let parts = [city, county].compactMap { $0 }.filter { !$0.isEmpty }
        return parts.isEmpty ? nil : parts.joined(separator: ", ")
    }
}

// MARK: - Bookings

/// A booking as the customer sees it (`Booking`), plus what only the admin needs.
struct AdminBooking: Decodable {
    let booking: Booking
    let customerUserId: UUID
    let customerNote: String?
    let createdAt: Date

    static let columns = Booking.columns + ",customer_user_id,customer_note,created_at"

    private enum CodingKeys: String, CodingKey {
        case customerUserId, customerNote, createdAt
    }

    init(from decoder: Decoder) throws {
        booking = try Booking(from: decoder)
        let values = try decoder.container(keyedBy: CodingKeys.self)
        customerUserId = try values.decode(UUID.self, forKey: .customerUserId)
        customerNote = try values.decodeIfPresent(String.self, forKey: .customerNote)
        createdAt = try values.decode(Date.self, forKey: .createdAt)
    }
}

struct AdminBookingItem: Identifiable {
    let details: AdminBooking
    let customerName: String

    var booking: Booking { details.booking }
    var id: UUID { details.booking.id }
}

// MARK: - Expeditions

struct AdminExpeditionItem: Identifiable {
    let expedition: Expedition
    let organizerName: String

    /// The rest of `Expedition` is optional.
    static let columns = "id,user_id,title,mountain,start_date,status"

    var id: UUID { expedition.id }
}

// MARK: - Posts

/// A reported post or comment.
struct AdminPostItem: Identifiable {
    let id: UUID
    let isComment: Bool
    let body: String
    let images: [String]
    let userId: UUID
    let authorName: String
    let createdAt: Date?
}

// MARK: - Emergency shares

/// One row of `admin_list_emergency_shares()`.
struct AdminEmergencyShare: Decodable, Identifiable {
    let id: UUID
    let sharerName: String?
    let sharerEmail: String?
    let label: String?
    let startedAt: Date
    let stoppedAt: Date?
    let lastLat: Double?
    let lastLng: Double?
    let lastElevationM: Double?
    let lastUpdatedAt: Date?
    let distanceKm: Double?
    let pointCount: Int?

    var isActive: Bool { stoppedAt == nil }

    var displayName: String {
        let name = sharerName ?? "Membru Alpora"
        guard let label, !label.isEmpty else { return name }
        return "\(name) · \(label)"
    }
}

// MARK: - Guide applications

struct AdminGuideApplication: Decodable {
    let id: UUID
    let userId: UUID
    let certificatePath: String?
    let yearsExperience: Int?
    let expertiseZones: [String]?
    let status: String
    let adminNote: String?
    let createdAt: Date

    static let columns = "id,user_id,certificate_path,years_experience,expertise_zones,status,admin_note,created_at"
}

struct AdminGuideItem: Identifiable {
    let application: AdminGuideApplication
    let person: ExpeditionPerson?

    var id: UUID { application.id }
    var name: String { person?.displayName ?? AdminFormat.unknownName }
    var isPending: Bool { application.status == "pending" }

    var statusLabel: String {
        switch application.status {
        case "pending": return "În așteptare"
        case "approved": return "Aprobată"
        case "rejected": return "Respinsă"
        default: return application.status
        }
    }

    var statusColor: Color {
        switch application.status {
        case "pending": return Brand.warning
        case "approved": return Brand.success
        case "rejected": return Brand.danger
        default: return .secondary
        }
    }
}

// MARK: - Emails

/// One row of `admin_search_email_log()`.
struct AdminEmail: Decodable, Identifiable {
    let messageId: String
    let templateName: String?
    let recipientEmail: String?
    let recipientName: String?
    let subject: String?
    let status: String
    let errorMessage: String?
    let queuedAt: Date

    var id: String { messageId }

    var title: String {
        if let subject, !subject.isEmpty { return subject }
        return typeLabel ?? "Fără subiect"
    }

    var recipient: String {
        let parts = [recipientName, recipientEmail].compactMap { $0 }.filter { !$0.isEmpty }
        return parts.isEmpty ? "Destinatar necunoscut" : parts.joined(separator: " · ")
    }

    /// Same labels as alpora.ro/admin/email-log.
    var statusLabel: String {
        switch status {
        case "sent": return "Trimis"
        case "pending": return "În așteptare"
        case "failed": return "Eșuat"
        case "dlq": return "Eșuat definitiv"
        case "bounced": return "Respins"
        case "complained": return "Reclamat (spam)"
        case "suppressed": return "Netrimis"
        default: return status
        }
    }

    var statusColor: Color {
        switch status {
        case "sent": return Brand.success
        case "pending": return Brand.warning
        case "failed", "dlq", "bounced", "complained": return Brand.danger
        default: return .secondary
        }
    }

    var typeLabel: String? {
        guard let templateName else { return nil }
        if templateName.hasPrefix("admin-broadcast") { return "Mesaj către membri" }
        if templateName.hasPrefix("onboarding-") { return "Prima ascensiune" }
        return Self.typeLabels[templateName]
    }

    private static let typeLabels: [String: String] = [
        "new-trails": "Trasee noi",
        "weekly-digest": "Rezumat săptămânal",
        "welcome": "Bun venit",
        "message-received": "Mesaj nou",
        "friend-request": "Cerere de prietenie",
        "organizer-approved": "Organizator aprobat",
        "organizer-rejected": "Organizator respins",
        "user-verified": "Cont verificat",
        "user-verification-rejected": "Verificare respinsă",
        "user-verification-revoked": "Verificare retrasă",
        "admin-login-alert": "Alertă de conectare",
        "emergency-share-start": "Urgență: locație pornită",
        "emergency-share-stale": "Urgență: fără poziție nouă",
        "daily-admin-report": "Raport zilnic",
        "new-booking": "Rezervare nouă",
        "admin-export-link": "Export de date",
        "signup": "Confirmare cont",
        "magiclink": "Link de conectare",
        "recovery": "Resetare parolă",
        "invite": "Invitație",
        "email_change": "Schimbare email",
        "reauthentication": "Cod de confirmare",
    ]
}

// MARK: - Health check

/// One row of `admin_health_check()`; `status` is ok, warn or fail.
struct AdminCheck: Decodable, Identifiable {
    let checkName: String
    let status: String
    let detail: String?

    var id: String { checkName }
    var isFailed: Bool { status == "fail" }
    var isWarning: Bool { status == "warn" }

    var statusLabel: String { isFailed ? "Eroare" : isWarning ? "Atenție" : "În regulă" }
    var color: Color { isFailed ? Brand.danger : isWarning ? Brand.warning : Brand.success }
    var systemImage: String {
        isFailed ? "xmark.circle.fill" : isWarning ? "exclamationmark.triangle.fill" : "checkmark.circle.fill"
    }
    /// Problems first.
    var order: Int { isFailed ? 0 : isWarning ? 1 : 2 }
}

// MARK: - Formats

enum AdminFormat {
    static let unknownName = "Nume indisponibil"

    static func dateTime(_ date: Date) -> String { dateTimeFormatter.string(from: date) }

    static func number(_ n: Int) -> String {
        n.formatted(.number.locale(Locale(identifier: "ro_RO")))
    }

    private static let dateTimeFormatter: DateFormatter = {
        let f = DateFormatter()
        f.locale = Locale(identifier: "ro_RO")
        f.dateFormat = "d MMM yyyy, HH:mm"
        return f
    }()
}
