import Foundation
import Supabase

/// Network calls for emergency contacts and the emergency live share
/// (tables `emergency_contacts`, `emergency_shares`; RPCs from
/// supabase/migrations/20260917090000 and 20260917120000).
enum EmergencyService {

    // MARK: Contacts

    static func fetchContacts() async throws -> [EmergencyContact] {
        try await supabase
            .from("emergency_contacts")
            .select(EmergencyContact.columns)
            .order("created_at", ascending: true)
            .execute()
            .value
    }

    /// Creation goes through `add_emergency_contact` (Pro gate + max 5, Romanian errors).
    static func addContact(_ input: EmergencyContactInput) async throws {
        try await supabase
            .rpc("add_emergency_contact", params: EmergencyAddContactParams(
                _full_name: input.trimmedName,
                _phone: input.trimmedPhone,
                _email: input.trimmedEmail,
                _relationship: input.trimmedRelationship
            ))
            .execute()
    }

    static func updateContact(id: UUID, _ input: EmergencyContactInput) async throws {
        try await supabase
            .from("emergency_contacts")
            .update(EmergencyContactUpdate(
                fullName: input.trimmedName,
                phone: input.trimmedPhone,
                email: input.trimmedEmail,
                relationship: input.trimmedRelationship
            ), returning: .minimal)
            .eq("id", value: id)
            .execute()
    }

    static func deleteContact(id: UUID) async throws {
        try await supabase
            .from("emergency_contacts")
            .delete(returning: .minimal)
            .eq("id", value: id)
            .execute()
    }

    // MARK: Emergency live share

    static func startShare(label: String?) async throws -> EmergencyStartResult {
        let rows: [EmergencyStartResult] = try await supabase
            .rpc("start_emergency_share", params: EmergencyStartParams(_label: label))
            .execute()
            .value
        guard let row = rows.first else {
            throw EmergencyServiceError.message("Nu s-a putut porni locația de urgență.")
        }
        return row
    }

    static func updateLocation(shareId: UUID, latitude: Double, longitude: Double, elevation: Double?) async throws {
        try await supabase
            .rpc("update_emergency_share_location", params: EmergencyUpdateParams(
                _id: shareId, _lat: latitude, _lng: longitude, _elevation_m: elevation
            ))
            .execute()
    }

    static func stopShare(id: UUID) async throws {
        try await supabase
            .rpc("stop_emergency_share", params: EmergencyIdParams(_id: id))
            .execute()
    }

    static func activeShare() async throws -> EmergencyActiveShare? {
        let rows: [EmergencyActiveShare] = try await supabase
            .rpc("get_my_active_emergency_share")
            .execute()
            .value
        return rows.first
    }

    static func track(shareId: UUID) async throws -> [EmergencyTrackPoint] {
        try await supabase
            .rpc("get_my_emergency_share_track", params: EmergencyIdParams(_id: shareId))
            .execute()
            .value
    }
}

/// Network calls for the friends-only live location (tables `location_shares`,
/// `location_share_recipients`; RPCs from 20260913160000 / 20260913210000).
enum LiveShareService {

    /// Returns the new share id. Server enforces Pro + "only friends".
    static func start(recipientIds: [UUID], label: String?) async throws -> UUID {
        try await supabase
            .rpc("start_location_share", params: LiveShareStartParams(_recipient_ids: recipientIds, _label: label))
            .execute()
            .value
    }

    static func updateLocation(shareId: UUID, latitude: Double, longitude: Double, elevation: Double?) async throws {
        try await supabase
            .rpc("update_shared_location", params: LiveShareUpdateParams(
                _share_id: shareId, _lat: latitude, _lng: longitude, _elevation_m: elevation
            ))
            .execute()
    }

    static func stop(shareId: UUID) async throws {
        try await supabase
            .rpc("stop_location_share", params: LiveShareStopParams(_share_id: shareId))
            .execute()
    }

    static func myActiveShare() async throws -> LiveShareMine? {
        let rows: [LiveShareMine] = try await supabase
            .rpc("get_my_active_share")
            .execute()
            .value
        return rows.first
    }

    static func sharedWithMe() async throws -> [LiveShareFriendLocation] {
        try await supabase
            .rpc("get_shared_locations_for_me")
            .execute()
            .value
    }
}

enum EmergencyServiceError: LocalizedError {
    case message(String)
    var errorDescription: String? {
        switch self {
        case .message(let m): return m
        }
    }
}

// MARK: - RPC parameter payloads (names exactly as in SQL)

private struct EmergencyIdParams: Encodable {
    let _id: UUID
}

private struct EmergencyStartParams: Encodable {
    let _label: String?
    enum CodingKeys: String, CodingKey { case _label }
    func encode(to encoder: Encoder) throws {
        var c = encoder.container(keyedBy: CodingKeys.self)
        try c.encode(_label, forKey: ._label)
    }
}

private struct EmergencyUpdateParams: Encodable {
    let _id: UUID
    let _lat: Double
    let _lng: Double
    let _elevation_m: Double?
    enum CodingKeys: String, CodingKey { case _id, _lat, _lng, _elevation_m }
    func encode(to encoder: Encoder) throws {
        var c = encoder.container(keyedBy: CodingKeys.self)
        try c.encode(_id, forKey: ._id)
        try c.encode(_lat, forKey: ._lat)
        try c.encode(_lng, forKey: ._lng)
        try c.encode(_elevation_m, forKey: ._elevation_m)
    }
}

private struct EmergencyAddContactParams: Encodable {
    let _full_name: String
    let _phone: String
    let _email: String?
    let _relationship: String?
    enum CodingKeys: String, CodingKey { case _full_name, _phone, _email, _relationship }
    func encode(to encoder: Encoder) throws {
        var c = encoder.container(keyedBy: CodingKeys.self)
        try c.encode(_full_name, forKey: ._full_name)
        try c.encode(_phone, forKey: ._phone)
        try c.encode(_email, forKey: ._email)
        try c.encode(_relationship, forKey: ._relationship)
    }
}

/// UPDATE body: snake_case keys, explicit nulls so a cleared field is really cleared.
private struct EmergencyContactUpdate: Encodable {
    let fullName: String
    let phone: String
    let email: String?
    let relationship: String?
    enum CodingKeys: String, CodingKey {
        case fullName = "full_name", phone, email, relationship
    }
    func encode(to encoder: Encoder) throws {
        var c = encoder.container(keyedBy: CodingKeys.self)
        try c.encode(fullName, forKey: .fullName)
        try c.encode(phone, forKey: .phone)
        try c.encode(email, forKey: .email)
        try c.encode(relationship, forKey: .relationship)
    }
}

private struct LiveShareStartParams: Encodable {
    let _recipient_ids: [UUID]
    let _label: String?
    enum CodingKeys: String, CodingKey { case _recipient_ids, _label }
    func encode(to encoder: Encoder) throws {
        var c = encoder.container(keyedBy: CodingKeys.self)
        try c.encode(_recipient_ids, forKey: ._recipient_ids)
        try c.encode(_label, forKey: ._label)
    }
}

private struct LiveShareUpdateParams: Encodable {
    let _share_id: UUID
    let _lat: Double
    let _lng: Double
    let _elevation_m: Double?
    enum CodingKeys: String, CodingKey { case _share_id, _lat, _lng, _elevation_m }
    func encode(to encoder: Encoder) throws {
        var c = encoder.container(keyedBy: CodingKeys.self)
        try c.encode(_share_id, forKey: ._share_id)
        try c.encode(_lat, forKey: ._lat)
        try c.encode(_lng, forKey: ._lng)
        try c.encode(_elevation_m, forKey: ._elevation_m)
    }
}

private struct LiveShareStopParams: Encodable {
    let _share_id: UUID
}
