import SwiftUI

/// Emergency contacts (CRUD on `emergency_contacts`, max 5, Pro feature).
///
/// Public, no parameters. It has no NavigationStack of its own: push it with a
/// NavigationLink (e.g. from Profile), or wrap it in a NavigationStack in a sheet.
struct EmergencyContactsView: View {
    @Environment(AppState.self) private var appState
    @State private var contacts: [EmergencyContact] = []
    @State private var isLoading = false
    @State private var loadError: String?
    @State private var didLoad = false
    @State private var draft: EmergencyContactDraft?
    @State private var pendingDelete: EmergencyContact?
    @State private var actionError: String?
    @State private var gate: EmergencyGateSheet?

    private var canAddMore: Bool { contacts.count < EmergencyContact.maxCount }
    /// With an unknown Pro status (profile not loaded yet) the server decides.
    private var mayAdd: Bool { appState.isPro || appState.isProUnknown }

    var body: some View {
        List {
            if !appState.isSignedIn {
                signedOutSection
            } else {
                if !appState.isPro && !appState.isProUnknown { proSection }
                contactsSection
                infoSection
            }
        }
        .listStyle(.insetGrouped)
        .navigationTitle("Contacte de urgență")
        .navigationBarTitleDisplayMode(.inline)
        .toolbar {
            ToolbarItem(placement: .topBarTrailing) {
                if appState.isSignedIn && mayAdd && canAddMore && didLoad {
                    Button {
                        openAdd()
                    } label: {
                        Label("Adaugă", systemImage: "plus")
                    }
                }
            }
        }
        .refreshable { await load() }
        .task(id: appState.userId) { await load() }
        .sheet(item: $draft) { item in
            EmergencyContactEditorView(draft: item) { await load() }
        }
        .confirmationDialog(
            "Elimini contactul?",
            isPresented: Binding(get: { pendingDelete != nil }, set: { if !$0 { pendingDelete = nil } }),
            titleVisibility: .visible,
            presenting: pendingDelete
        ) { contact in
            Button("Elimină", role: .destructive) {
                Task { await delete(contact) }
            }
            Button("Anulează", role: .cancel) {}
        } message: { contact in
            Text("\(contact.fullName) nu va mai fi anunțat dacă pornești locația live de urgență.")
        }
        .alert("Nu am putut finaliza", isPresented: Binding(get: { actionError != nil }, set: { if !$0 { actionError = nil } })) {
            Button("OK", role: .cancel) {}
        } message: {
            Text(actionError ?? "")
        }
        .emergencyGate($gate)
    }

    // MARK: Sections

    private var signedOutSection: some View {
        Section {
            VStack(spacing: 12) {
                Image(systemName: "person.crop.circle.badge.exclamationmark")
                    .font(.system(size: 40))
                    .foregroundStyle(Brand.primary)
                Text("Autentifică-te ca să îți gestionezi contactele de urgență.")
                    .font(.subheadline)
                    .multilineTextAlignment(.center)
                Button("Autentificare") { gate = .auth }
                    .buttonStyle(PrimaryButtonStyle())
            }
            .frame(maxWidth: .infinity)
            .padding(.vertical, 8)
        }
    }

    private var proSection: some View {
        Section {
            Button {
                gate = .paywall
            } label: {
                HStack(spacing: 12) {
                    Image(systemName: "lock.fill")
                        .foregroundStyle(.white)
                        .frame(width: 36, height: 36)
                        .background(Brand.pro, in: Circle())
                    VStack(alignment: .leading, spacing: 2) {
                        Text("Funcție Alpora Pro")
                            .font(.subheadline.weight(.bold))
                            .foregroundStyle(.primary)
                        Text("Adaugă persoane de încredere care sunt anunțate automat când pornești locația live de urgență.")
                            .font(.caption)
                            .foregroundStyle(.secondary)
                    }
                }
            }
        }
    }

    @ViewBuilder
    private var contactsSection: some View {
        Section {
            if isLoading && !didLoad {
                HStack {
                    Spacer()
                    ProgressView("Se încarcă…")
                    Spacer()
                }
            } else if let loadError {
                VStack(alignment: .leading, spacing: 8) {
                    Label(loadError, systemImage: "exclamationmark.triangle")
                        .font(.subheadline)
                        .foregroundStyle(Brand.danger)
                    Button("Reîncearcă") { Task { await load() } }
                }
            } else if contacts.isEmpty {
                VStack(spacing: 10) {
                    Image(systemName: "shield.lefthalf.filled")
                        .font(.system(size: 34))
                        .foregroundStyle(.secondary)
                    Text("Niciun contact de urgență")
                        .font(.headline)
                    Text("Adaugă până la \(EmergencyContact.maxCount) persoane de încredere. Nu trebuie să aibă cont Alpora.")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                        .multilineTextAlignment(.center)
                    if mayAdd {
                        Button {
                            openAdd()
                        } label: {
                            Label("Adaugă contact", systemImage: "plus")
                        }
                        .buttonStyle(.borderedProminent)
                        .padding(.top, 4)
                    }
                }
                .frame(maxWidth: .infinity)
                .padding(.vertical, 8)
            } else {
                ForEach(contacts) { contact in
                    EmergencyContactRow(contact: contact)
                        .contentShape(Rectangle())
                        .onTapGesture { draft = EmergencyContactDraft(contact: contact) }
                        .swipeActions(edge: .trailing) {
                            Button(role: .destructive) {
                                pendingDelete = contact
                            } label: {
                                Label("Elimină", systemImage: "trash")
                            }
                            Button {
                                draft = EmergencyContactDraft(contact: contact)
                            } label: {
                                Label("Editează", systemImage: "pencil")
                            }
                            .tint(Brand.primary)
                        }
                        .contextMenu {
                            Button {
                                draft = EmergencyContactDraft(contact: contact)
                            } label: {
                                Label("Editează", systemImage: "pencil")
                            }
                            Button(role: .destructive) {
                                pendingDelete = contact
                            } label: {
                                Label("Elimină", systemImage: "trash")
                            }
                        }
                }
            }
        } header: {
            if !contacts.isEmpty {
                Text("\(contacts.count) din \(EmergencyContact.maxCount)")
            }
        } footer: {
            if !contacts.isEmpty {
                Text("Atinge un contact ca să-l editezi sau glisează spre stânga ca să-l elimini.")
            }
        }
    }

    private var infoSection: some View {
        Section("Cum funcționează") {
            Label("Când pornești locația live de urgență, contactele cu email primesc automat un link către poziția ta. SMS-ul pentru toate contactele se deschide gata scris, tu doar îl trimiți.", systemImage: "antenna.radiowaves.left.and.right")
            Label("Dacă locația nu se mai actualizează 20 de minute, contactele cu email sunt anunțate din nou.", systemImage: "clock.badge.exclamationmark")
            Label("Apelul la 112 sau Salvamont rămâne mereu gratuit, din ecranul SOS.", systemImage: "phone.fill")
        }
        .font(.footnote)
        .foregroundStyle(.secondary)
    }

    // MARK: Actions

    private func openAdd() {
        if let g = EmergencyGateSheet.check(appState, needsPro: true) {
            gate = g
            return
        }
        guard canAddMore else {
            actionError = "Poți adăuga cel mult \(EmergencyContact.maxCount) contacte de urgență."
            return
        }
        draft = EmergencyContactDraft()
    }

    private func load() async {
        guard appState.isSignedIn else {
            contacts = []
            didLoad = false
            return
        }
        isLoading = true
        async let profile: Void = appState.refreshProfileIfMissing()
        do {
            contacts = try await EmergencyService.fetchContacts()
            loadError = nil
            didLoad = true
        } catch {
            if !didLoad {
                loadError = EmergencyErrorText.message(error, fallback: "Nu am putut încărca contactele.")
            }
        }
        isLoading = false
        await profile
    }

    private func delete(_ contact: EmergencyContact) async {
        do {
            try await EmergencyService.deleteContact(id: contact.id)
            contacts.removeAll { $0.id == contact.id }
        } catch {
            actionError = EmergencyErrorText.message(error, fallback: "Nu am putut elimina contactul.")
        }
        pendingDelete = nil
    }
}

/// One row in the contacts list.
struct EmergencyContactRow: View {
    let contact: EmergencyContact

    var body: some View {
        HStack(spacing: 12) {
            EmergencyInitialsBadge(initials: contact.initials, color: Brand.danger, size: 40)
            VStack(alignment: .leading, spacing: 2) {
                HStack(spacing: 6) {
                    Text(contact.fullName)
                        .font(.subheadline.weight(.semibold))
                        .lineLimit(1)
                    if let rel = contact.relationship, !rel.isEmpty {
                        Text(rel)
                            .font(.caption2.weight(.semibold))
                            .padding(.horizontal, 6).padding(.vertical, 2)
                            .background(Color(UIColor.tertiarySystemFill), in: Capsule())
                            .foregroundStyle(.secondary)
                            .lineLimit(1)
                    }
                }
                Text(contact.phone)
                    .font(.caption)
                    .foregroundStyle(.secondary)
                if let email = contact.email, !email.isEmpty {
                    Text(email)
                        .font(.caption)
                        .foregroundStyle(.secondary)
                        .lineLimit(1)
                }
            }
            Spacer(minLength: 0)
        }
        .padding(.vertical, 2)
    }
}

// MARK: - Editor

/// Draft for the add/edit sheet (contactId == nil means "add").
struct EmergencyContactDraft: Identifiable {
    let id = UUID()
    var contactId: UUID?
    var input: EmergencyContactInput

    init() {
        contactId = nil
        input = EmergencyContactInput(fullName: "", phone: "", email: "", relationship: "")
    }

    init(contact: EmergencyContact) {
        contactId = contact.id
        input = EmergencyContactInput(
            fullName: contact.fullName,
            phone: contact.phone,
            email: contact.email ?? "",
            relationship: contact.relationship ?? ""
        )
    }
}

struct EmergencyContactEditorView: View {
    @Environment(\.dismiss) private var dismiss
    @State private var input: EmergencyContactInput
    @State private var isSaving = false
    @State private var errorText: String?
    @State private var showPicker = false
    private let contactId: UUID?
    private let onSaved: () async -> Void

    init(draft: EmergencyContactDraft, onSaved: @escaping () async -> Void) {
        _input = State(initialValue: draft.input)
        contactId = draft.contactId
        self.onSaved = onSaved
    }

    private var isEditing: Bool { contactId != nil }
    private var canSave: Bool { !input.trimmedName.isEmpty && !input.trimmedPhone.isEmpty && !isSaving }

    var body: some View {
        NavigationStack {
            Form {
                if !isEditing {
                    Section {
                        Button {
                            showPicker = true
                        } label: {
                            Label("Importă din Agendă", systemImage: "person.crop.circle.badge.plus")
                        }
                    } footer: {
                        Text("Alegi un contact din telefon; completăm noi numele, numărul și emailul.")
                    }
                }

                Section {
                    TextField("Nume (ex: Maria Popescu)", text: $input.fullName)
                        .textContentType(.name)
                        .textInputAutocapitalization(.words)
                    TextField("Telefon (07xx xxx xxx)", text: $input.phone)
                        .textContentType(.telephoneNumber)
                        .keyboardType(.phonePad)
                    TextField("Relație (ex: soție, tată, prieten)", text: $input.relationship)
                        .textInputAutocapitalization(.sentences)
                    TextField("Email (opțional)", text: $input.email)
                        .textContentType(.emailAddress)
                        .keyboardType(.emailAddress)
                        .textInputAutocapitalization(.never)
                        .autocorrectionDisabled()
                } header: {
                    Text("Date contact")
                } footer: {
                    Text("Numele și telefonul sunt obligatorii. Persoana nu trebuie să aibă cont Alpora.")
                }

                if let errorText {
                    Section {
                        Label(errorText, systemImage: "exclamationmark.triangle.fill")
                            .foregroundStyle(Brand.danger)
                            .font(.subheadline)
                    }
                }
            }
            .navigationTitle(isEditing ? "Editează contactul" : "Contact nou")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("Anulează") { dismiss() }
                }
                ToolbarItem(placement: .confirmationAction) {
                    if isSaving {
                        ProgressView()
                    } else {
                        Button(isEditing ? "Salvează" : "Adaugă") {
                            Task { await save() }
                        }
                        .disabled(!canSave)
                    }
                }
            }
            .background(
                EmergencyContactPickerPresenter(isPresented: $showPicker) { picked in
                    if !picked.fullName.isEmpty { input.fullName = picked.fullName }
                    if !picked.phone.isEmpty { input.phone = picked.phone }
                    if !picked.email.isEmpty { input.email = picked.email }
                }
                .frame(width: 0, height: 0)
            )
        }
        .interactiveDismissDisabled(isSaving)
    }

    private func save() async {
        guard canSave else {
            errorText = "Numele și numărul de telefon sunt obligatorii."
            return
        }
        isSaving = true
        errorText = nil
        do {
            if let contactId {
                try await EmergencyService.updateContact(id: contactId, input)
            } else {
                try await EmergencyService.addContact(input)
            }
            await onSaved()
            isSaving = false
            dismiss()
        } catch {
            isSaving = false
            errorText = EmergencyErrorText.message(error, fallback: "Nu am putut salva contactul.")
        }
    }
}
