import SwiftUI
import MapKit
import CoreLocation
import UIKit

/// SOS screen, presented as a fullScreenCover from RootView (`appState.showEmergency`).
///
/// Always free: calling 112 / Salvamont and reading/sharing your own coordinates.
/// Pro: the emergency live location (public tracking link for the emergency contacts).
struct EmergencyHomeView: View {
    @Environment(AppState.self) private var appState
    @Environment(\.dismiss) private var dismiss
    @Environment(\.openURL) private var openURL
    @Environment(\.scenePhase) private var scenePhase

    @State private var model = EmergencyViewModel()
    @State private var gate: EmergencyGateSheet?
    @State private var smsDraft: EmergencySMSDraft?
    @State private var showStopConfirm = false
    @State private var showDeniedWarning = false
    /// Number that could not be called from this device.
    @State private var failedCallNumber: String?
    @State private var copiedNumber: String?
    @State private var showSMSUnavailable = false
    @State private var copiedCoordinates = false
    @State private var copiedLink = false
    @State private var mapPosition: MapCameraPosition = .userLocation(fallback: .automatic)

    private var locator: EmergencyLocationManager { .shared }
    private var showsCallFailed: Binding<Bool> {
        Binding(get: { failedCallNumber != nil }, set: { if !$0 { failedCallNumber = nil } })
    }

    var body: some View {
        NavigationStack {
            ScrollView {
                VStack(spacing: 16) {
                    callButtons
                    coordinatesCard
                    liveEmergencySection
                    moreSection
                    safetyTipsCard
                }
                .padding(16)
            }
            .background(Brand.background)
            .navigationTitle("Urgență")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .topBarLeading) {
                    Button("Închide") { dismiss() }
                }
            }
            .refreshable { await load() }
        }
        .onAppear { locator.beginViewing() }
        .onDisappear { locator.endViewing() }
        .task(id: appState.userId) { await load() }
        .task(id: model.active?.id ?? locator.emergencyShareId) {
            // While a share is active, refresh distance / last update / track every 30 s.
            guard model.active != nil || locator.emergencyShareId != nil else { return }
            while !Task.isCancelled {
                try? await Task.sleep(nanoseconds: 30 * 1_000_000_000)
                if Task.isCancelled { break }
                await model.refreshActive()
            }
        }
        .onChange(of: scenePhase) { _, phase in
            if phase == .active { Task { await load() } }
        }
        .sheet(item: $smsDraft) { draft in
            EmergencyMessageComposer(recipients: draft.recipients, body: draft.body) {
                smsDraft = nil
            }
            .ignoresSafeArea()
        }
        .confirmationDialog("Oprești locația de urgență?", isPresented: $showStopConfirm, titleVisibility: .visible) {
            Button("Oprește locația", role: .destructive) {
                Task { await model.stop() }
            }
            Button("Continuă partajarea", role: .cancel) {}
        } message: {
            Text("Contactele nu îți vor mai vedea poziția live.")
        }
        .confirmationDialog("Accesul la locație e oprit", isPresented: $showDeniedWarning, titleVisibility: .visible) {
            Button("Deschide Setările") {
                if let url = EmergencySystemLinks.settings { openURL(url) }
            }
            Button("Pornește oricum", role: .destructive) { Task { await start() } }
            Button("Anulează", role: .cancel) {}
        } message: {
            Text("Contactele vor fi anunțate, dar nu îți vor vedea poziția.")
        }
        .alert("Apelul nu a pornit", isPresented: showsCallFailed, presenting: failedCallNumber) { number in
            Button("Copiază numărul") { UIPasteboard.general.string = number }
            Button("OK", role: .cancel) {}
        } message: { number in
            Text("Acest dispozitiv nu poate suna. Formează \(number) de pe un telefon.")
        }
        .alert("SMS indisponibil", isPresented: $showSMSUnavailable) {
            Button("OK", role: .cancel) {}
        } message: {
            Text("Acest dispozitiv nu poate trimite SMS. Folosește „Trimite linkul” ca să-l trimiți pe WhatsApp sau altă aplicație.")
        }
        .emergencyGate($gate)
    }

    // MARK: - Call buttons (always free)

    private var callButtons: some View {
        VStack(spacing: 8) {
            HStack(spacing: 12) {
                EmergencyCallButton(title: "Sună 112", subtitle: "Urgențe", systemImage: "phone.fill", color: Brand.danger) {
                    call(Config.emergencyPhone)
                }
                EmergencyCallButton(title: "Sună Salvamont", subtitle: "0SALVAMONT", systemImage: "cross.case.fill", color: Brand.primary) {
                    call(Config.salvamontPhone)
                }
            }
            HStack(spacing: 12) {
                phoneNumber(Config.emergencyPhone)
                phoneNumber(Config.salvamontPhoneDisplay)
            }
            Text("Apelurile la 112 sunt gratuite și funcționează prin orice rețea disponibilă, chiar dacă operatorul tău nu are semnal.")
                .font(.caption)
                .foregroundStyle(.secondary)
                .multilineTextAlignment(.center)
                .frame(maxWidth: .infinity)
        }
    }

    /// The number itself, always visible, for devices that cannot place calls.
    private func phoneNumber(_ number: String) -> some View {
        HStack(spacing: 8) {
            Text(number)
                .font(.subheadline.weight(.semibold))
                .monospacedDigit()
                .textSelection(.enabled)
            Button {
                UIPasteboard.general.string = number
                copiedNumber = number
                Task {
                    try? await Task.sleep(nanoseconds: 2 * 1_000_000_000)
                    if copiedNumber == number { copiedNumber = nil }
                }
            } label: {
                Image(systemName: copiedNumber == number ? "checkmark" : "doc.on.doc")
            }
            .accessibilityLabel("Copiază numărul \(number)")
        }
        .frame(maxWidth: .infinity)
    }

    // MARK: - Coordinates (always free)

    private var coordinatesCard: some View {
        TimelineView(.periodic(from: .now, by: 5)) { context in
            VStack(alignment: .leading, spacing: 12) {
                HStack {
                    Label("Coordonatele mele", systemImage: "location.fill")
                        .font(.headline)
                    Spacer()
                }
                if let loc = locator.location {
                    coordinatesContent(loc, now: context.date)
                } else if locator.isDenied {
                    Text("Accesul la locație e oprit. Pornește-l din Setări → Alpora → Localizare, ca să-ți vezi coordonatele.")
                        .font(.subheadline)
                        .foregroundStyle(.secondary)
                    Button {
                        if let url = EmergencySystemLinks.settings { openURL(url) }
                    } label: {
                        Label("Deschide Setările", systemImage: "gear")
                    }
                    .buttonStyle(.bordered)
                } else if !locator.isAuthorized {
                    Text("Permite accesul la locație ca să-ți vezi coordonatele exacte, pe care le poți dicta la 112 sau Salvamont.")
                        .font(.subheadline)
                        .foregroundStyle(.secondary)
                    Button {
                        locator.requestAuthorization()
                    } label: {
                        Label("Permite accesul la locație", systemImage: "location")
                    }
                    .buttonStyle(.borderedProminent)
                } else {
                    HStack(spacing: 10) {
                        ProgressView()
                        Text("Se caută semnalul GPS… Ieși într-o zonă deschisă dacă durează.")
                            .font(.subheadline)
                            .foregroundStyle(.secondary)
                    }
                }
            }
            .alporaCard()
        }
    }

    @ViewBuilder
    private func coordinatesContent(_ loc: CLLocation, now: Date) -> some View {
        let accuracy = Int(loc.horizontalAccuracy.rounded())
        VStack(alignment: .leading, spacing: 4) {
            Text(EmergencyCoordinateText.decimal(loc.coordinate))
                .font(.system(.title3, design: .monospaced, weight: .bold))
                .textSelection(.enabled)
                .lineLimit(1)
                .minimumScaleFactor(0.6)
            Text(EmergencyCoordinateText.dms(loc.coordinate))
                .font(.system(.footnote, design: .monospaced))
                .foregroundStyle(.secondary)
                .textSelection(.enabled)
        }
        HStack(spacing: 8) {
            EmergencyStatTile(value: loc.verticalAccuracy > 0 ? "\(Int(loc.altitude.rounded())) m" : "–", caption: "Altitudine")
            EmergencyStatTile(value: "±\(accuracy) m", caption: "Precizie")
            EmergencyStatTile(value: EmergencyTimeText.ago(loc.timestamp, now: now), caption: "Actualizat")
        }
        if locator.isReducedAccuracy {
            Label("Locația precisă e oprită pentru Alpora, așa că poziția poate fi greșită cu câțiva kilometri. Pornește „Locație precisă” din Setări → Alpora → Localizare.", systemImage: "exclamationmark.triangle.fill")
                .font(.caption.weight(.semibold))
                .foregroundStyle(Brand.danger)
            EmergencySettingsButton()
        } else if accuracy > 50 {
            Label("Precizie slabă. Dacă poți, ieși într-o zonă deschisă și așteaptă câteva secunde.", systemImage: "exclamationmark.triangle.fill")
                .font(.caption)
                .foregroundStyle(Brand.warning)
        }
        HStack(spacing: 10) {
            Button {
                UIPasteboard.general.string = EmergencyCoordinateText.shareText(for: loc)
                flash($copiedCoordinates)
            } label: {
                Label(copiedCoordinates ? "Copiat" : "Copiază", systemImage: copiedCoordinates ? "checkmark" : "doc.on.doc")
                    .frame(maxWidth: .infinity)
            }
            .buttonStyle(.bordered)
            ShareLink(item: EmergencyCoordinateText.shareText(for: loc)) {
                Label("Trimite", systemImage: "square.and.arrow.up")
                    .frame(maxWidth: .infinity)
            }
            .buttonStyle(.bordered)
        }
    }

    // MARK: - Emergency live location (Pro)

    @ViewBuilder
    private var liveEmergencySection: some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack(spacing: 8) {
                Label("Locație live de urgență", systemImage: "dot.radiowaves.left.and.right")
                    .font(.headline)
                Spacer()
                EmergencyProBadge()
            }
            Text("Alpora nu anunță 112 sau Salvamont și nu este un serviciu de salvare. În pericol, sună întâi la 112.")
                .font(.caption)
                .foregroundStyle(.secondary)
            if let error = model.errorText {
                Label(error, systemImage: "exclamationmark.triangle.fill")
                    .font(.subheadline)
                    .foregroundStyle(Brand.danger)
            }
            if !isActive && locator.hasPendingStop(.emergency, userId: appState.userId) {
                EmergencyPendingStopNote(people: "Contactele")
            }
            if !appState.isSignedIn {
                Text("Contactele tale de încredere primesc un link către poziția ta live, actualizată la fiecare 30 de secunde, chiar și cu ecranul blocat, cât timp Alpora rămâne deschisă în fundal.")
                    .font(.subheadline)
                    .foregroundStyle(.secondary)
                Button("Autentifică-te") { gate = .auth }
                    .buttonStyle(PrimaryButtonStyle())
            } else if let active = model.active {
                activeShareContent(active)
            } else if let local = locator.share(.emergency) {
                localShareContent(local)
            } else if !model.didLoadShare || (!model.contactsLoaded && model.errorText == nil) {
                HStack {
                    Spacer()
                    ProgressView()
                    Spacer()
                }
                .padding(.vertical, 8)
            } else if appState.isProUnknown {
                EmergencyRetryRow(text: "Nu am putut verifica abonamentul. Verifică semnalul și încearcă din nou.") { await load() }
            } else if !appState.isPro {
                Text("Contactele tale de încredere primesc un link către poziția ta live: automat pe email și prin SMS trimis de pe telefonul tău. Dacă nu se mai actualizează 20 de minute, contactele cu email sunt anunțate din nou.")
                    .font(.subheadline)
                    .foregroundStyle(.secondary)
                Button {
                    gate = .paywall
                } label: {
                    Label("Activează Alpora Pro", systemImage: "crown.fill")
                }
                .buttonStyle(PrimaryButtonStyle(color: Brand.pro))
            } else if !model.contactsLoaded {
                EmergencyRetryRow(text: "Contactele de urgență nu s-au încărcat. Verifică semnalul și încearcă din nou.") { await load() }
            } else if model.contacts.isEmpty {
                Text("Ai nevoie de cel puțin un contact de urgență înainte să pornești.")
                    .font(.subheadline)
                    .foregroundStyle(.secondary)
                NavigationLink {
                    EmergencyContactsView()
                } label: {
                    Label("Adaugă un contact de urgență", systemImage: "person.badge.plus")
                        .font(.headline)
                        .frame(maxWidth: .infinity)
                        .padding(.vertical, 12)
                }
                .buttonStyle(.borderedProminent)
            } else {
                startContent
            }
        }
        .alporaCard()
    }

    private var startContent: some View {
        VStack(alignment: .leading, spacing: 12) {
            Text("La pornire trimitem contactelor cu email linkul către locația ta live și îți deschidem SMS-ul gata scris pentru contacte: apasă „Trimite”. Dacă locația nu se mai actualizează 20 de minute, contactele cu email sunt anunțate din nou.")
                .font(.subheadline)
                .foregroundStyle(.secondary)
            if !hasEmailContact {
                Label("Niciun contact nu are email, deci alerta automată după 20 de minute nu ajunge la nimeni. Adaugă o adresă la Contacte de urgență.", systemImage: "exclamationmark.triangle.fill")
                    .font(.caption)
                    .foregroundStyle(Brand.warning)
            }
            TextField("Unde ești? (ex: Vârful Omu, opțional)", text: $model.label)
                .textFieldStyle(.roundedBorder)
                .submitLabel(.done)
            VStack(alignment: .leading, spacing: 8) {
                Text("VOR FI ANUNȚAȚI")
                    .font(.caption2.weight(.bold))
                    .foregroundStyle(.secondary)
                ForEach(model.contacts) { contact in
                    HStack(spacing: 10) {
                        EmergencyInitialsBadge(initials: contact.initials, color: Brand.danger, size: 30)
                        VStack(alignment: .leading, spacing: 0) {
                            Text(contact.fullName).font(.subheadline.weight(.semibold))
                            Text(contact.phone).font(.caption).foregroundStyle(.secondary)
                        }
                        Spacer()
                    }
                }
            }
            Button {
                Task { await startSharing() }
            } label: {
                HStack {
                    if model.isStarting {
                        ProgressView().tint(.white)
                    } else {
                        Image(systemName: "dot.radiowaves.left.and.right")
                    }
                    Text("Pornește locația de urgență")
                }
            }
            .buttonStyle(PrimaryButtonStyle(color: Brand.danger))
            .disabled(model.isStarting)
            Text("Se oprește automat după 12 ore. Locația se trimite și cu ecranul blocat, dar nu și dacă închizi Alpora din lista de aplicații recente.")
                .font(.caption)
                .foregroundStyle(.secondary)
                .frame(maxWidth: .infinity)
                .multilineTextAlignment(.center)
        }
    }

    private func activeShareContent(_ active: EmergencyActiveShare) -> some View {
        TimelineView(.periodic(from: .now, by: 15)) { context in
            VStack(alignment: .leading, spacing: 12) {
                HStack {
                    HStack(spacing: 6) {
                        Circle().fill(.white).frame(width: 7, height: 7)
                        Text("ACTIVĂ").font(.caption.weight(.heavy))
                    }
                    .padding(.horizontal, 10).padding(.vertical, 5)
                    .background(Brand.danger, in: Capsule())
                    .foregroundStyle(.white)
                    Spacer()
                    Text(EmergencyTimeText.elapsed(since: active.startedAt, now: context.date))
                        .font(.subheadline.weight(.bold))
                        .monospacedDigit()
                }
                if let label = active.label, !label.isEmpty {
                    Label(label, systemImage: "mappin.and.ellipse")
                        .font(.subheadline)
                }
                onlineStatusRow(lastUpdatedAt: active.lastUpdatedAt, now: context.date)
                EmergencyKeepOpenNotice(locator: locator)
                HStack(spacing: 8) {
                    EmergencyStatTile(value: EmergencyTimeText.km(active.distanceKm), caption: "Parcurs")
                    EmergencyStatTile(value: elevationText(active.lastElevationM), caption: "Altitudine")
                    EmergencyStatTile(value: agoText(active.lastUpdatedAt, now: context.date), caption: "Ultima poz.")
                }
                trackMap
                linkBox(active)
                if model.justStarted && hasEmailContact {
                    Label("Am trimis email contactelor care au adresa completată. Pe celelalte anunță-le prin SMS, cu butonul de mai sus.", systemImage: "checkmark.circle.fill")
                        .font(.caption)
                        .foregroundStyle(Brand.success)
                }
                stopButton
            }
        }
    }

    /// The share saved on the phone, shown when the server cannot be reached (for
    /// example the app was reopened without signal): it is still running and can be stopped.
    private func localShareContent(_ share: EmergencyStoredShare) -> some View {
        TimelineView(.periodic(from: .now, by: 15)) { context in
            VStack(alignment: .leading, spacing: 12) {
                Label("Locația de urgență e activă \(EmergencyTimeText.elapsed(since: share.startedAt, now: context.date))", systemImage: "dot.radiowaves.left.and.right")
                    .font(.subheadline.weight(.bold))
                    .foregroundStyle(Brand.danger)
                Text("Nu am putut încărca linkul și detaliile. Telefonul continuă să încerce să trimită poziția.")
                    .font(.caption)
                    .foregroundStyle(.secondary)
                onlineStatusRow(lastUpdatedAt: locator.lastEmergencyUpload, now: context.date)
                EmergencyKeepOpenNotice(locator: locator)
                stopButton
            }
        }
    }

    private var stopButton: some View {
        Button(role: .destructive) {
            showStopConfirm = true
        } label: {
            HStack {
                if model.isStopping { ProgressView() }
                Text("Oprește locația de urgență")
            }
            .frame(maxWidth: .infinity)
            .padding(.vertical, 6)
        }
        .buttonStyle(.bordered)
        .tint(Brand.danger)
        .disabled(model.isStopping)
    }

    @ViewBuilder
    private func onlineStatusRow(lastUpdatedAt: Date?, now: Date) -> some View {
        if locator.isDenied || (!locator.isAuthorized && locator.authorizationStatus != .notDetermined) {
            Label("Accesul la locație e oprit, contactele nu îți văd poziția. Pornește-l din Setări.", systemImage: "location.slash.fill")
                .font(.caption.weight(.semibold))
                .foregroundStyle(Brand.danger)
        } else {
            let silentFor = agoText(lastUpdatedAt, now: now)
            switch EmergencyOnlineStatus.from(lastUpdatedAt: lastUpdatedAt, now: now) {
            case .online:
                Label("Online: contactele te văd live", systemImage: "circle.fill")
                    .font(.caption.weight(.semibold))
                    .foregroundStyle(Brand.success)
            case .offline:
                Label("Offline de \(silentFor): verifică semnalul GPS și internetul", systemImage: "circle.fill")
                    .font(.caption.weight(.semibold))
                    .foregroundStyle(Brand.warning)
            case .waiting:
                Label("Se conectează…", systemImage: "circle.dotted")
                    .font(.caption.weight(.semibold))
                    .foregroundStyle(.secondary)
            }
        }
        if let error = locator.uploadError {
            Label(error, systemImage: "wifi.exclamationmark")
                .font(.caption)
                .foregroundStyle(Brand.warning)
        } else if let sent = locator.lastEmergencyUpload {
            Text("Ultima trimitere din telefon: acum \(EmergencyTimeText.ago(sent, now: now))")
                .font(.caption)
                .foregroundStyle(.secondary)
        }
    }

    private var trackMap: some View {
        Map(position: $mapPosition) {
            UserAnnotation()
            MapPolyline(coordinates: model.track.map(\.coordinate))
                .stroke(Brand.danger, lineWidth: 4)
        }
        .mapControls {
            MapUserLocationButton()
            MapCompass()
        }
        .frame(height: 220)
        .clipShape(RoundedRectangle(cornerRadius: 12, style: .continuous))
    }

    private func linkBox(_ active: EmergencyActiveShare) -> some View {
        VStack(alignment: .leading, spacing: 10) {
            Text("LINK PUBLIC DE URMĂRIRE")
                .font(.caption2.weight(.bold))
                .foregroundStyle(.secondary)
            Text(active.trackingURL.absoluteString)
                .font(.system(.caption, design: .monospaced))
                .lineLimit(1)
                .truncationMode(.middle)
                .textSelection(.enabled)
                .padding(10)
                .frame(maxWidth: .infinity, alignment: .leading)
                .background(Color(UIColor.tertiarySystemGroupedBackground), in: RoundedRectangle(cornerRadius: 10, style: .continuous))
            HStack(spacing: 10) {
                Button {
                    UIPasteboard.general.string = active.trackingURL.absoluteString
                    flash($copiedLink)
                } label: {
                    Label(copiedLink ? "Copiat" : "Copiază", systemImage: copiedLink ? "checkmark" : "doc.on.doc")
                        .frame(maxWidth: .infinity)
                }
                .buttonStyle(.bordered)
                ShareLink(item: active.trackingURL,
                          subject: Text("Locația mea live de urgență"),
                          message: Text(active.shareMessage)) {
                    Label("Trimite linkul", systemImage: "square.and.arrow.up")
                        .frame(maxWidth: .infinity)
                }
                .buttonStyle(.bordered)
            }
            if !model.contactPhones.isEmpty {
                Button {
                    sendSMS(active)
                } label: {
                    Label("Trimite SMS contactelor", systemImage: "message.fill")
                        .frame(maxWidth: .infinity)
                }
                .buttonStyle(.borderedProminent)
                .tint(Brand.primary)
            }
        }
    }

    // MARK: - Links to other screens

    private var moreSection: some View {
        VStack(spacing: 0) {
            NavigationLink {
                LiveShareView()
            } label: {
                EmergencyNavRow(systemImage: "person.2.wave.2.fill",
                                title: "Locație live cu prietenii",
                                subtitle: "Vezi prietenii pe hartă și arată-le unde ești",
                                showsPro: true)
            }
            Divider().padding(.leading, 52)
            NavigationLink {
                EmergencyContactsView()
            } label: {
                EmergencyNavRow(systemImage: "person.crop.circle.badge.exclamationmark",
                                title: "Contacte de urgență",
                                subtitle: model.contactsLoaded ? "\(model.contacts.count) din \(EmergencyContact.maxCount) contacte" : "Primesc linkul când pornești locația de urgență",
                                showsPro: true)
            }
        }
        .buttonStyle(.plain)
        .alporaCard()
    }

    // MARK: - Safety tips

    private var safetyTipsCard: some View {
        VStack(alignment: .leading, spacing: 10) {
            Label("Sfaturi de siguranță", systemImage: "lightbulb.fill")
                .font(.headline)
            EmergencyTipRow(systemImage: "phone.arrow.up.right", text: "La 112 spune clar: ce s-a întâmplat, unde ești (coordonatele de mai sus), câte persoane sunt și cum se simt.")
            EmergencyTipRow(systemImage: "figure.stand", text: "Dacă te-ai rătăcit, oprește-te și rămâi pe loc. E mult mai ușor să fii găsit.")
            EmergencyTipRow(systemImage: "thermometer.snowflake", text: "Păstrează căldura: un strat de haine în plus, izolează-te de sol, folosește folia de supraviețuire.")
            EmergencyTipRow(systemImage: "battery.25", text: "Economisește bateria: redu luminozitatea și închide aplicațiile de care nu ai nevoie.")
            EmergencyTipRow(systemImage: "flashlight.on.fill", text: "Semnal de primejdie montană: 6 semnale pe minut (fluier sau lanternă), apoi un minut pauză.")
        }
        .alporaCard()
    }

    // MARK: - Actions

    private func call(_ number: String) {
        guard let url = EmergencySystemLinks.call(number) else { return }
        openURL(url) { accepted in
            if !accepted { failedCallNumber = number }
        }
    }

    /// Only contacts with an email address are alerted by the server.
    private var hasEmailContact: Bool { model.contacts.contains { !($0.email ?? "").isEmpty } }

    private var isActive: Bool { model.active != nil || locator.emergencyShareId != nil }

    private func load() async {
        async let profile: Void = appState.refreshProfileIfMissing()
        await model.load(signedIn: appState.isSignedIn)
        await profile
    }

    /// Without location access the contacts would get a link that never shows a position,
    /// so the user is told first; alerting them can still help, so it is not blocked.
    private func startSharing() async {
        if await locator.requestAuthorizationAndWait() {
            await start()
        } else {
            showDeniedWarning = true
        }
    }

    /// The server alerts the contacts by email; the SMS leaves from this phone, so it is
    /// opened right away, already written, and the user only taps send.
    private func start() async {
        await model.start()
        guard model.justStarted, let active = model.active,
              !model.contactPhones.isEmpty else { return }
        sendSMS(active)
    }

    private func sendSMS(_ active: EmergencyActiveShare) {
        guard EmergencyMessageComposer.canSendText else {
            showSMSUnavailable = true
            return
        }
        smsDraft = EmergencySMSDraft(recipients: model.contactPhones, body: active.shareMessage)
    }

    private func elevationText(_ meters: Double?) -> String {
        guard let meters else { return "–" }
        return "\(Int(meters.rounded())) m"
    }

    private func agoText(_ date: Date?, now: Date) -> String {
        guard let date else { return "–" }
        return EmergencyTimeText.ago(date, now: now)
    }

    private func flash(_ flag: Binding<Bool>) {
        flag.wrappedValue = true
        Task {
            try? await Task.sleep(nanoseconds: 2 * 1_000_000_000)
            flag.wrappedValue = false
        }
    }
}

// MARK: - Pieces

private struct EmergencyCallButton: View {
    let title: String
    let subtitle: String
    let systemImage: String
    let color: Color
    let action: () -> Void

    var body: some View {
        Button(action: action) {
            VStack(spacing: 6) {
                Image(systemName: systemImage)
                    .font(.system(size: 30, weight: .bold))
                Text(title)
                    .font(.headline)
                    .multilineTextAlignment(.center)
                    .lineLimit(2)
                    .minimumScaleFactor(0.8)
                Text(subtitle)
                    .font(.caption.weight(.semibold))
                    .opacity(0.85)
            }
            .foregroundStyle(.white)
            .frame(maxWidth: .infinity, minHeight: 120)
            .padding(.vertical, 8)
            .background(color, in: RoundedRectangle(cornerRadius: 18, style: .continuous))
        }
        .buttonStyle(.plain)
        .accessibilityLabel(title)
    }
}

private struct EmergencyNavRow: View {
    let systemImage: String
    let title: String
    let subtitle: String
    var showsPro = false

    var body: some View {
        HStack(spacing: 12) {
            Image(systemName: systemImage)
                .font(.system(size: 17, weight: .semibold))
                .foregroundStyle(Brand.primary)
                .frame(width: 40, height: 40)
                .background(Brand.primary.opacity(0.12), in: RoundedRectangle(cornerRadius: 10, style: .continuous))
            VStack(alignment: .leading, spacing: 2) {
                HStack(spacing: 6) {
                    Text(title).font(.subheadline.weight(.semibold))
                    if showsPro { EmergencyProBadge() }
                }
                Text(subtitle).font(.caption).foregroundStyle(.secondary)
            }
            Spacer()
            Image(systemName: "chevron.right")
                .font(.caption.weight(.bold))
                .foregroundStyle(.tertiary)
        }
        .padding(.vertical, 8)
        .contentShape(Rectangle())
    }
}

private struct EmergencyTipRow: View {
    let systemImage: String
    let text: String

    var body: some View {
        HStack(alignment: .top, spacing: 10) {
            Image(systemName: systemImage)
                .foregroundStyle(Brand.primary)
                .frame(width: 22)
            Text(text)
                .font(.subheadline)
                .fixedSize(horizontal: false, vertical: true)
        }
    }
}

/// Small gold "PRO" capsule.
struct EmergencyProBadge: View {
    var body: some View {
        Text("PRO")
            .font(.caption2.weight(.heavy))
            .padding(.horizontal, 6).padding(.vertical, 2)
            .background(Brand.pro, in: Capsule())
            .foregroundStyle(.white)
    }
}
