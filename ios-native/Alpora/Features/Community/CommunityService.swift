import Foundation
import Supabase

/// Network calls for Comunitate (expeditions, guides, accommodation).
///
/// RLS recap (checked on the live database):
/// * `expeditions`, `expedition_participants`, `profiles`: SELECT only for signed-in users.
/// * `guide_services`, `guide_partners`, `accommodation_partners`: SELECT for everyone
///   (active rows only). We still select explicit public columns, never
///   `commission_rate_pct` / `stripe_connect_account_id`.
enum CommunityService {

    // MARK: Expeditions

    /// Upcoming expeditions (today or later, not canceled/finalized), with
    /// organizer, participants and whether `userId` has joined.
    static func fetchUpcomingExpeditions(userId: UUID) async throws -> [ExpeditionItem] {
        let today = CommunityFormat.isoDay.string(from: Date())
        let rows: [Expedition] = try await supabase
            .from("expeditions")
            .select(Expedition.columns)
            .gte("start_date", value: today)
            .in("status", values: ["active", "full"])
            .order("start_date", ascending: true)
            .limit(200)
            .execute()
            .value
        return try await enrich(rows, userId: userId)
    }

    static func fetchExpedition(id: UUID, userId: UUID) async throws -> ExpeditionItem? {
        let rows: [Expedition] = try await supabase
            .from("expeditions")
            .select(Expedition.columns)
            .eq("id", value: id)
            .limit(1)
            .execute()
            .value
        return try await enrich(rows, userId: userId).first
    }

    static func join(expeditionId: UUID, userId: UUID) async throws {
        try await supabase
            .from("expedition_participants")
            .insert(ExpeditionJoinInsert(expeditionId: expeditionId, userId: userId), returning: .minimal)
            .execute()
    }

    static func leave(expeditionId: UUID, userId: UUID) async throws {
        try await supabase
            .from("expedition_participants")
            .delete(returning: .minimal)
            .eq("expedition_id", value: expeditionId)
            .eq("user_id", value: userId)
            .execute()
    }

    /// The trail linked to an expedition (`route_id`), light columns.
    /// `routes` is readable only through SECURITY DEFINER RPCs, so go through the Routes module.
    @MainActor
    static func fetchRoute(id: UUID) async throws -> Route? {
        await RoutesService.route(id: id)
    }

    private static func enrich(_ list: [Expedition], userId: UUID) async throws -> [ExpeditionItem] {
        guard !list.isEmpty else { return [] }
        let blocked = await ModerationService.blockedIds()
        // An expedition the user already joined stays visible, so they can leave it.
        let ids: [any PostgrestFilterValue] = list.map { $0.id as any PostgrestFilterValue }
        let parts: [ExpeditionParticipantRow] = try await supabase
            .from("expedition_participants")
            .select("expedition_id,user_id")
            .in("expedition_id", values: ids)
            .execute()
            .value

        var personIds = Set(list.map(\.userId))
        for part in parts { personIds.insert(part.userId) }
        let people: [ExpeditionPerson]
        if personIds.isEmpty {
            people = []
        } else {
            let values: [any PostgrestFilterValue] = personIds.map { $0 as any PostgrestFilterValue }
            people = try await supabase
                .from("profiles")
                .select(ExpeditionPerson.columns)
                .in("user_id", values: values)
                .execute()
                .value
        }
        var byId: [UUID: ExpeditionPerson] = [:]
        for p in people { byId[p.userId] = p }

        return list.compactMap { exp in
            let mine = parts.filter { $0.expeditionId == exp.id }
            let isJoined = mine.contains { $0.userId == userId }
            if blocked.contains(exp.userId) && !isJoined { return nil }
            return ExpeditionItem(
                expedition: exp,
                organizer: byId[exp.userId],
                participants: mine.filter { !blocked.contains($0.userId) }.compactMap { byId[$0.userId] },
                participantCount: mine.count,
                isJoined: isJoined
            )
        }
    }

    // MARK: Guides

    static func fetchGuideServices() async throws -> [GuideService] {
        try await supabase
            .from("guide_services")
            .select(GuideService.columns)
            .eq("active", value: true)
            .order("created_at", ascending: false)
            .execute()
            .value
    }

    // MARK: Accommodation

    static func fetchStays() async throws -> [StayPartner] {
        try await supabase
            .from("accommodation_partners")
            .select(StayPartner.listColumns)
            .eq("active", value: true)
            .order("created_at", ascending: false)
            .execute()
            .value
    }

    static func fetchStay(id: UUID) async throws -> StayPartner? {
        let rows: [StayPartner] = try await supabase
            .from("accommodation_partners")
            .select(StayPartner.detailColumns)
            .eq("id", value: id)
            .eq("active", value: true)
            .limit(1)
            .execute()
            .value
        return rows.first
    }
}

/// INSERT body for `expedition_participants` (snake_case keys: the encoder doesn't convert).
private struct ExpeditionJoinInsert: Encodable {
    let expeditionId: UUID
    let userId: UUID
    enum CodingKeys: String, CodingKey {
        case expeditionId = "expedition_id"
        case userId = "user_id"
    }
}
