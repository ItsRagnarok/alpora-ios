import Foundation

/// One row of `public.profiles` (the columns the app reads).
struct Profile: Codable, Identifiable, Hashable {
    let id: UUID
    let userId: UUID
    var fullName: String?
    var avatarUrl: String?
    var city: String?
    var county: String?
    var bio: String?
    var experienceLevel: String?
    var favoriteMountains: String?
    var mainGear: String?
    var phone: String?
    var founderMember: Bool?
    var founderNumber: Int?
    var verified: Bool?
    var guideVerified: Bool?
    var scoreTotal: Int?
    var referralCode: String?
    var proActive: Bool?
    var proActivatedAt: Date?
    var sherpaEnabled: Bool?
    var createdAt: Date?

    static let columns = "id,user_id,full_name,avatar_url,city,county,bio,experience_level,favorite_mountains,main_gear,founder_member,founder_number,verified,guide_verified,score_total,referral_code,pro_active,pro_activated_at,sherpa_enabled,created_at"

    var displayName: String { (fullName?.isEmpty == false ? fullName : nil) ?? "Drumeț Alpora" }
    var avatarURL: URL? { avatarUrl.flatMap(URL.init(string:)) }
    var initials: String {
        let parts = displayName.split(separator: " ").prefix(2)
        return parts.compactMap { $0.first.map(String.init) }.joined().uppercased()
    }
}
