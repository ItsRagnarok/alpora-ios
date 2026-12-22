import SwiftUI

/// "Editează profilul" (same fields as the web profile sheet, minus the photo).
struct ProfileEditView: View {
    let onSaved: () -> Void

    @Environment(AppState.self) private var appState
    @Environment(\.dismiss) private var dismiss

    @State private var draft: ProfileDraft
    /// Fixed when the sheet opens; `init` runs again whenever the parent re-renders.
    @State private var original: ProfileDraft
    /// The phone can be edited and saved only after the saved one is known.
    @State private var phoneLoaded: Bool
    @State private var phoneLoadFailed = false
    @State private var isSaving = false
    @State private var errorMessage: String?

    init(profile: Profile?, phone: String?, phoneLoaded: Bool, onSaved: @escaping () -> Void) {
        let d = ProfileDraft(profile: profile, phone: phone)
        _draft = State(initialValue: d)
        _original = State(initialValue: d)
        _phoneLoaded = State(initialValue: phoneLoaded)
        self.onSaved = onSaved
    }

    var body: some View {
        NavigationStack {
            Form {
                Section("Despre tine") {
                    TextField("Nume complet", text: $draft.fullName)
                        .textContentType(.name)
                        .textInputAutocapitalization(.words)
                    TextField("Oraș", text: $draft.city)
                        .textContentType(.addressCity)
                    Picker("Județ", selection: $draft.county) {
                        Text("—").tag("")
                        ForEach(ProfileCounties.all, id: \.self) { county in
                            Text(county).tag(county)
                        }
                        // Keep a legacy value that is not in the list selectable.
                        if !draft.county.isEmpty && !ProfileCounties.all.contains(draft.county) {
                            Text(draft.county).tag(draft.county)
                        }
                    }
                    phoneRow
                }

                Section {
                    TextField("Câteva cuvinte despre tine și turele tale", text: $draft.bio, axis: .vertical)
                        .lineLimit(3...6)
                } header: {
                    Text("Bio")
                }

                Section("Pe munte") {
                    Picker("Nivel de experiență", selection: $draft.experienceLevel) {
                        ForEach(ProfileExperienceLevel.allCases) { level in
                            Text(level.label).tag(level)
                        }
                    }
                    TextField("Munți preferați (ex.: Făgăraș, Bucegi)", text: $draft.favoriteMountains, axis: .vertical)
                        .lineLimit(1...3)
                }

                Section {
                    Text("Telefonul nu este afișat public pe profilul tău.")
                        .font(.footnote)
                        .foregroundStyle(.secondary)
                }

                if let errorMessage {
                    Section {
                        Label(errorMessage, systemImage: "exclamationmark.triangle.fill")
                            .foregroundStyle(Brand.danger)
                            .font(.footnote)
                    }
                }
            }
            .navigationTitle("Editează profilul")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("Anulează") { dismiss() }
                        .disabled(isSaving)
                }
                ToolbarItem(placement: .confirmationAction) {
                    if isSaving {
                        ProgressView()
                    } else {
                        Button("Salvează", action: save)
                            .fontWeight(.semibold)
                            .disabled(draft == original)
                    }
                }
            }
            .interactiveDismissDisabled(isSaving || draft != original)
            .task { await loadPhone() }
        }
    }

    @ViewBuilder
    private var phoneRow: some View {
        if phoneLoaded {
            TextField("Telefon", text: $draft.phone)
                .keyboardType(.phonePad)
                .textContentType(.telephoneNumber)
        } else {
            HStack {
                Text("Telefon").foregroundStyle(.secondary)
                Spacer()
                if phoneLoadFailed {
                    Button("Nu s-a încărcat. Reîncearcă") { Task { await loadPhone() } }
                        .font(.footnote)
                } else {
                    ProgressView()
                }
            }
        }
    }

    private func loadPhone() async {
        guard !phoneLoaded else { return }
        phoneLoadFailed = false
        do {
            let phone = try await ProfileService.fetchMyPhone() ?? ""
            draft.phone = phone
            original.phone = phone
            phoneLoaded = true
        } catch {
            phoneLoadFailed = true
        }
    }

    private func save() {
        errorMessage = nil
        guard !draft.fullName.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else {
            errorMessage = "Numele nu poate fi gol."
            return
        }
        guard draft.phone.count <= 20 else {
            errorMessage = "Numărul de telefon e prea lung."
            return
        }
        guard let uid = appState.userId else {
            errorMessage = "Nu ești autentificat."
            return
        }
        isSaving = true
        let toSave = draft
        let base = original
        let includePhone = phoneLoaded
        Task {
            defer { isSaving = false }
            do {
                try await ProfileService.updateProfile(userId: uid, draft: toSave, original: base, phoneLoaded: includePhone)
                if let fresh = try? await ProfileService.fetchProfile(userId: uid) {
                    appState.profile = fresh
                }
                onSaved()
                dismiss()
            } catch {
                errorMessage = ProfileService.message(for: error, fallback: "Salvarea a eșuat. Verifică conexiunea și încearcă din nou.")
            }
        }
    }
}
