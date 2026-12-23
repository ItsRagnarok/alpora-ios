import SwiftUI
import Supabase

// MARK: - Form data

/// Minimum experience, with the labels of the website's form.
enum ExpeditionMinLevel {
    static let all = ["beginner", "intermediate", "advanced", "expert"]
    /// The website offers these when creating; "expert" only when editing.
    static let forNew = ["beginner", "intermediate", "advanced"]

    static func label(_ value: String) -> String {
        switch value {
        case "beginner": return "Începător"
        case "intermediate": return "Intermediar"
        case "advanced": return "Avansat"
        case "expert": return "Expert"
        default: return value
        }
    }
}

/// Fields of the expedition form, in screen order.
enum ExpeditionField: CaseIterable {
    case title, description, mountain, route, county, startLocation, startDate
    case maxAltitude, elevationGain, accommodation, carSeats, minLevel
}

/// The form as typed. Same fields, limits and defaults as alpora.ro
/// (`expeditions.new.tsx`, `expeditions.$id.edit.tsx`).
struct ExpeditionDraft: Equatable {
    static let stayOptions = ["Cort", "Refugiu", "Cabană", "Fără cazare"]

    var title = ""
    var description = ""
    var mountain = ""
    var route = ""
    var county = ""
    var startLocation = ""
    var startDate: Date?
    var startTime = ExpeditionDraft.time("08:00")
    var difficulty: Difficulty = .intermediate
    var maxParticipants = 6
    var status = "active"
    var maxAltitude = ""
    var elevationGain = ""
    var accommodation = ""
    var carSeats = ""
    var minLevel = ""
    var gear = ""

    init() {}

    init(_ e: Expedition) {
        title = e.title
        description = e.description ?? ""
        mountain = e.mountain ?? ""
        route = e.route ?? ""
        county = e.county ?? ""
        startLocation = e.startLocation ?? ""
        startDate = e.startDate
        startTime = Self.time(e.timeLabel ?? "08:00")
        difficulty = e.difficulty ?? .intermediate
        maxParticipants = e.maxParticipants ?? 6
        status = e.status ?? "active"
        maxAltitude = e.maxAltitude.map(String.init) ?? ""
        elevationGain = e.elevationGain.map(String.init) ?? ""
        accommodation = e.accommodationType ?? ""
        carSeats = e.availableCarSeats.map(String.init) ?? ""
        minLevel = e.minExperienceLevel ?? ""
        gear = e.recommendedGear ?? ""
    }

    private static let timeFormatter: DateFormatter = {
        let f = DateFormatter()
        f.locale = Locale(identifier: "en_US_POSIX")
        f.dateFormat = "HH:mm"
        return f
    }()

    /// Only the hour and minute of the result matter.
    private static func time(_ s: String) -> Date { timeFormatter.date(from: s) ?? Date() }

    private static func trim(_ s: String) -> String { s.trimmingCharacters(in: .whitespacesAndNewlines) }

    /// Text cut at the maximum lengths, like `maxLength` on the website.
    func clamped() -> ExpeditionDraft {
        var d = self
        d.title = String(title.prefix(120))
        d.description = String(description.prefix(2000))
        d.mountain = String(mountain.prefix(120))
        d.route = String(route.prefix(500))
        d.startLocation = String(startLocation.prefix(120))
        d.accommodation = String(accommodation.prefix(200))
        d.gear = String(gear.prefix(1000))
        return d
    }

    func errors(isNew: Bool) -> [ExpeditionField: String] {
        var e: [ExpeditionField: String] = [:]
        if Self.trim(title).count < 3 { e[.title] = "Titlu prea scurt" }
        if Self.trim(description).count < 10 { e[.description] = "Descriere prea scurtă" }
        if Self.trim(mountain).count < 2 { e[.mountain] = "Specifică masivul" }
        if Self.trim(route).count < 3 { e[.route] = "Specifică traseul" }
        if county.isEmpty { e[.county] = "Alege un județ" }
        if Self.trim(startLocation).count < 2 { e[.startLocation] = "Specifică localitatea de plecare" }
        if startDate == nil { e[.startDate] = "Alege data" }
        // Required when creating, optional when editing.
        let low = isNew ? 1 : 0
        e[.maxAltitude] = Self.numberError(maxAltitude, low...9000, missing: isNew ? "Introdu altitudinea maximă" : nil,
                                           tooLow: "Altitudinea trebuie să fie pozitivă")
        e[.elevationGain] = Self.numberError(elevationGain, low...20000, missing: isNew ? "Introdu diferența de nivel" : nil,
                                             tooLow: "Diferența trebuie să fie pozitivă")
        e[.carSeats] = Self.numberError(carSeats, 0...50, missing: isNew ? "Introdu locurile disponibile" : nil,
                                        tooLow: "Valoare invalidă")
        if isNew {
            if accommodation.isEmpty { e[.accommodation] = "Alege tipul de cazare" }
            if minLevel.isEmpty { e[.minLevel] = "Alege nivelul minim" }
        }
        return e
    }

    private static func numberError(_ text: String, _ range: ClosedRange<Int>, missing: String?, tooLow: String) -> String? {
        let t = trim(text)
        if t.isEmpty { return missing }
        guard let n = Int(t) else { return "Valoare invalidă" }
        if n < range.lowerBound { return tooLow }
        return n > range.upperBound ? "Valoare prea mare" : nil
    }

    /// The columns both website forms send. Empty optional fields go as null, so they can be cleared.
    var values: [String: AnyJSON] {
        func text(_ s: String) -> AnyJSON { .string(Self.trim(s)) }
        func number(_ s: String) -> AnyJSON { Int(Self.trim(s)).map { AnyJSON.integer($0) } ?? .null }
        func optional(_ s: String) -> AnyJSON { Self.trim(s).isEmpty ? .null : text(s) }
        return [
            "title": text(title),
            "description": text(description),
            "mountain": text(mountain),
            "route": text(route),
            "county": .string(county),
            "start_location": text(startLocation),
            "start_date": startDate.map { AnyJSON.string(CommunityFormat.isoDay.string(from: $0)) } ?? .null,
            "start_time": .string(Self.timeFormatter.string(from: startTime)),
            "difficulty": .string(difficulty.rawValue),
            "max_participants": .integer(maxParticipants),
            "recommended_gear": text(gear),
            "max_altitude": number(maxAltitude),
            "elevation_gain": number(elevationGain),
            "accommodation_type": optional(accommodation),
            "available_car_seats": number(carSeats),
            "min_experience_level": optional(minLevel),
        ]
    }
}

// MARK: - Network

/// Organizer tools for expeditions. RLS lets only the organizer change or delete the row.
enum ExpeditionEditorService {
    private struct FinalizeParams: Encodable { let _expedition_id: UUID }
    private struct PaidRow: Decodable { let paid: Bool? }

    static func fetch(id: UUID) async throws -> Expedition? {
        let rows: [Expedition] = try await supabase
            .from("expeditions")
            .select(Expedition.columns)
            .eq("id", value: id)
            .limit(1)
            .execute()
            .value
        return rows.first
    }

    static func create(_ draft: ExpeditionDraft, userId: UUID) async throws -> Expedition {
        var values = draft.values
        values["user_id"] = .string(userId.uuidString.lowercased())
        return try await supabase
            .from("expeditions")
            .insert(values)
            .select(Expedition.columns)
            .single()
            .execute()
            .value
    }

    static func update(id: UUID, _ draft: ExpeditionDraft) async throws -> Expedition {
        var values = draft.values
        values["status"] = .string(draft.status)
        return try await supabase
            .from("expeditions")
            .update(values)
            .eq("id", value: id)
            .select(Expedition.columns)
            .single()
            .execute()
            .value
    }

    static func delete(id: UUID) async throws {
        try await supabase
            .from("expeditions")
            .delete(returning: .minimal)
            .eq("id", value: id)
            .execute()
    }

    static func finalize(id: UUID) async throws {
        try await supabase.rpc("finalize_expedition", params: FinalizeParams(_expedition_id: id)).execute()
    }

    /// Whether the payment of a joined member was recorded.
    static func isPaid(expeditionId: UUID, userId: UUID) async throws -> Bool {
        let rows: [PaidRow] = try await supabase
            .from("expedition_participants")
            .select("paid")
            .eq("expedition_id", value: expeditionId)
            .eq("user_id", value: userId)
            .limit(1)
            .execute()
            .value
        return rows.first?.paid == true
    }

    /// Past expeditions of the organizer that are still open. The list shows only
    /// upcoming ones, so without these they could never be finalized in the app.
    static func fetchToFinalize(userId: UUID) async throws -> [ExpeditionItem] {
        let today = CommunityFormat.isoDay.string(from: Date())
        let rows: [Expedition] = try await supabase
            .from("expeditions")
            .select(Expedition.columns)
            .eq("user_id", value: userId)
            .lt("start_date", value: today)
            .in("status", values: ["active", "full"])
            .order("start_date", ascending: false)
            .limit(10)
            .execute()
            .value
        let items = try await withThrowingTaskGroup(of: ExpeditionItem?.self) { group in
            for row in rows {
                group.addTask { try await CommunityService.fetchExpedition(id: row.id, userId: userId) }
            }
            var found: [ExpeditionItem] = []
            for try await item in group {
                if let item { found.append(item) }
            }
            return found
        }
        return items.sorted { ($0.expedition.startDate ?? .distantPast) > ($1.expedition.startDate ?? .distantPast) }
    }

    private static let utcDay: DateFormatter = {
        let f = DateFormatter()
        f.locale = Locale(identifier: "en_US_POSIX")
        f.timeZone = TimeZone(identifier: "UTC")
        f.dateFormat = "yyyy-MM-dd"
        return f
    }()

    /// Same rule as the website and the server: still open and the start day has come (UTC day).
    static func canFinalize(_ e: Expedition) -> Bool {
        guard e.isOpen, let day = e.startDate else { return false }
        return CommunityFormat.isoDay.string(from: day) <= utcDay.string(from: Date())
    }

    /// Romanian text for an error; sentences raised by the database are shown as they are.
    static func message(_ error: Error, fallback: String) -> String {
        if let pg = error as? PostgrestError {
            switch pg.code {
            case "P0001": return pg.message
            case "42501": return "Nu ai permisiunea pentru această acțiune. Contul tău poate fi suspendat."
            case "23502": return "Completează toate câmpurile obligatorii."
            case "23514": return "Una dintre valori nu este validă."
            case "PGRST116": return "Expediția nu mai există."
            case "PGRST301", "PGRST303": return "Sesiunea a expirat. Reconectează-te."
            default: return fallback
            }
        }
        return CommunityErrorText.message(error, fallback: fallback)
    }
}

// MARK: - Screen

/// Create (`expedition == nil`) or edit an expedition. Present it in a sheet.
struct ExpeditionEditorView: View {
    let expedition: Expedition?
    let onSaved: (Expedition) -> Void

    @Environment(AppState.self) private var appState
    @Environment(\.dismiss) private var dismiss

    @State private var draft: ExpeditionDraft
    @State private var original: ExpeditionDraft
    @State private var showCalendar = false
    /// Field errors appear after the first try to save and go away once corrected.
    @State private var showErrors = false
    @State private var isSaving = false
    @State private var alertText: String?

    init(expedition: Expedition? = nil, onSaved: @escaping (Expedition) -> Void) {
        let d = expedition.map { ExpeditionDraft($0) } ?? ExpeditionDraft()
        _draft = State(initialValue: d)
        _original = State(initialValue: d)
        self.expedition = expedition
        self.onSaved = onSaved
    }

    private var isNew: Bool { expedition == nil }
    private var errors: [ExpeditionField: String] { showErrors ? draft.errors(isNew: isNew) : [:] }

    var body: some View {
        NavigationStack {
            Form {
                aboutSection
                placeSection
                dateSection
                groupSection
                trailSection
                gearSection
            }
            .scrollDismissesKeyboard(.interactively)
            .disabled(isSaving)
            .navigationTitle(isNew ? "Creează expediție" : "Editează expediția")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("Anulează") { dismiss() }
                        .disabled(isSaving)
                }
                ToolbarItem(placement: .confirmationAction) {
                    if isSaving {
                        ProgressView()
                            .accessibilityLabel(isNew ? "Se creează…" : "Se salvează…")
                    } else {
                        Button(isNew ? "Publică" : "Salvează", action: save)
                            .fontWeight(.semibold)
                            .disabled(!isNew && draft == original)
                    }
                }
            }
            .interactiveDismissDisabled(isSaving || draft != original)
            .onChange(of: draft) { _, new in
                let cut = new.clamped()
                if cut != new { draft = cut }
            }
            .alert("Alpora", isPresented: Binding(get: { alertText != nil }, set: { if !$0 { alertText = nil } })) {
                Button("OK", role: .cancel) {}
            } message: {
                Text(alertText ?? "")
            }
            .task { await refresh() }
        }
    }

    // MARK: Sections

    private var aboutSection: some View {
        Group {
            Section {
                TextField("Titlu expediție", text: $draft.title)
                errorRow(.title)
            } header: {
                Text("Titlu *")
            } footer: {
                if isNew { Text("Adună o echipă pentru următoarea ta tură.") }
            }
            Section("Descriere *") {
                TextField("Descriere", text: $draft.description, axis: .vertical)
                    .lineLimit(4...10)
                errorRow(.description)
            }
        }
    }

    private var placeSection: some View {
        Section("Unde *") {
            TextField("Munte / Masiv (ex. Munții Făgăraș)", text: $draft.mountain)
                .accessibilityLabel("Munte sau masiv")
            errorRow(.mountain)
            TextField("Traseu (ex. Bâlea Lac → Vf. Negoiu)", text: $draft.route, axis: .vertical)
                .lineLimit(1...4)
                .accessibilityLabel("Traseu")
            errorRow(.route)
            Picker("Județ", selection: $draft.county) {
                Text("Alege").tag("")
                ForEach(ProfileCounties.all, id: \.self) { county in
                    Text(county).tag(county)
                }
                // Keep a saved value that is not in the list selectable.
                if !draft.county.isEmpty && !ProfileCounties.all.contains(draft.county) {
                    Text(draft.county).tag(draft.county)
                }
            }
            errorRow(.county)
            TextField("Localitate plecare (ex. Victoria)", text: $draft.startLocation)
                .accessibilityLabel("Localitate plecare")
            errorRow(.startLocation)
        }
    }

    private var dateSection: some View {
        Section("Când *") {
            Button {
                if draft.startDate == nil { draft.startDate = today }
                withAnimation { showCalendar.toggle() }
            } label: {
                HStack {
                    Text("Dată").foregroundStyle(Color.primary)
                    Spacer()
                    Text(draft.startDate == nil ? "Alege data" : CommunityFormat.day(draft.startDate))
                }
            }
            .accessibilityHint("Deschide sau închide calendarul")
            if showCalendar { calendar }
            errorRow(.startDate)
            DatePicker("Oră plecare", selection: $draft.startTime, displayedComponents: .hourAndMinute)
                .environment(\.locale, Locale(identifier: "ro_RO"))
        }
    }

    private var today: Date { Calendar.current.startOfDay(for: Date()) }

    @ViewBuilder
    private var calendar: some View {
        let day = Binding<Date>(get: { draft.startDate ?? today }, set: { draft.startDate = $0 })
        Group {
            if isNew {
                DatePicker("Dată", selection: day, in: today..., displayedComponents: .date)
            } else {
                DatePicker("Dată", selection: day, displayedComponents: .date)
            }
        }
        .datePickerStyle(.graphical)
        .environment(\.locale, Locale(identifier: "ro_RO"))
    }

    private var groupSection: some View {
        Section("Grup") {
            Picker("Dificultate", selection: $draft.difficulty) {
                ForEach(Difficulty.allCases) { d in
                    Text(d.label).tag(d)
                }
            }
            Stepper("Nr. max. participanți: \(draft.maxParticipants)", value: $draft.maxParticipants, in: 1...50)
            Picker(isNew ? "Nivel minim *" : "Experiență minimă", selection: $draft.minLevel) {
                Text(isNew ? "Alege nivelul" : "Nespecificat").tag("")
                ForEach(isNew ? ExpeditionMinLevel.forNew : ExpeditionMinLevel.all, id: \.self) { value in
                    Text(ExpeditionMinLevel.label(value)).tag(value)
                }
            }
            errorRow(.minLevel)
            if !isNew {
                Picker("Status expediție", selection: $draft.status) {
                    Text("Activă").tag("active")
                    Text("Completă").tag("full")
                    Text("Anulată").tag("canceled")
                    if draft.status == "finalized" { Text("Finalizată").tag("finalized") }
                }
            }
        }
    }

    private var trailSection: some View {
        Section("Detalii expediție") {
            numberRow("Altitudine maximă (m)", example: "ex. 2544", text: $draft.maxAltitude)
            errorRow(.maxAltitude)
            numberRow("Diferență de nivel (m)", example: "ex. 1200", text: $draft.elevationGain)
            errorRow(.elevationGain)
            numberRow("Locuri în mașină", example: "ex. 3", text: $draft.carSeats)
            errorRow(.carSeats)
            if isNew {
                Picker("Tip cazare *", selection: $draft.accommodation) {
                    Text("Alege").tag("")
                    ForEach(ExpeditionDraft.stayOptions, id: \.self) { option in
                        Text(option).tag(option)
                    }
                }
                errorRow(.accommodation)
            } else {
                LabeledContent("Tip cazare") {
                    TextField("ex. cabană, cort, refugiu", text: $draft.accommodation)
                        .multilineTextAlignment(.trailing)
                        .accessibilityLabel("Tip cazare")
                }
            }
        }
    }

    private var gearSection: some View {
        Section("Echipament recomandat") {
            TextField("Bocanci, cască, jachetă vânt…", text: $draft.gear, axis: .vertical)
                .lineLimit(3...8)
                .accessibilityLabel("Echipament recomandat")
        }
    }

    private func numberRow(_ title: String, example: String, text: Binding<String>) -> some View {
        LabeledContent(isNew ? title + " *" : title) {
            TextField(example, text: text)
                .keyboardType(.numberPad)
                .multilineTextAlignment(.trailing)
                .accessibilityLabel(title)
        }
    }

    @ViewBuilder
    private func errorRow(_ field: ExpeditionField) -> some View {
        if let text = errors[field] {
            Label(text, systemImage: "exclamationmark.triangle.fill")
                .font(.footnote)
                .foregroundStyle(Brand.danger)
        }
    }

    // MARK: Actions

    /// Editing starts from the saved row, unless the user already typed something.
    private func refresh() async {
        guard let id = expedition?.id, let fresh = try? await ExpeditionEditorService.fetch(id: id),
              draft == original, !isSaving else { return }
        draft = ExpeditionDraft(fresh)
        original = draft
    }

    private func save() {
        guard !isSaving else { return }
        showErrors = true
        let found = draft.errors(isNew: isNew)
        if let first = ExpeditionField.allCases.compactMap({ found[$0] }).first {
            alertText = first
            return
        }
        guard let uid = appState.userId else {
            alertText = "Sesiunea a expirat. Reconectează-te."
            return
        }
        isSaving = true
        let toSave = draft
        Task {
            do {
                let saved: Expedition
                if let id = expedition?.id {
                    saved = try await ExpeditionEditorService.update(id: id, toSave)
                } else {
                    saved = try await ExpeditionEditorService.create(toSave, userId: uid)
                }
                // Stays busy while the sheet closes, so a second tap can't publish twice.
                onSaved(saved)
                dismiss()
            } catch {
                isSaving = false
                alertText = ExpeditionEditorService.message(error, fallback: "Nu s-a putut salva expediția. Încearcă din nou.")
            }
        }
    }
}
