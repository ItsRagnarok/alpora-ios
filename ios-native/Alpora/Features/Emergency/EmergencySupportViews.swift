import SwiftUI
import UIKit
import MessageUI
import Contacts
import ContactsUI

// MARK: - Local sign-in / paywall sheets

/// The emergency screen is a fullScreenCover, so the root `showAuth` /
/// `showPaywall` sheets can't appear above it. These screens present the
/// sign-in or paywall themselves instead.
enum EmergencyGateSheet: String, Identifiable {
    case auth, paywall
    var id: String { rawValue }

    /// nil when the action may go ahead. When the Pro status is not known (no signal
    /// at launch) the server decides, so a paying user never sees the paywall here.
    @MainActor
    static func check(_ appState: AppState, needsPro: Bool) -> EmergencyGateSheet? {
        if !appState.isSignedIn { return .auth }
        if needsPro && !appState.isPro && !appState.isProUnknown { return .paywall }
        return nil
    }
}

private struct EmergencyGateModifier: ViewModifier {
    @Environment(AppState.self) private var appState
    @Binding var gate: EmergencyGateSheet?

    func body(content: Content) -> some View {
        content
            .sheet(item: $gate) { sheet in
                Group {
                    switch sheet {
                    case .auth: AuthView().authNoticeBanner()
                    case .paywall: PaywallView()
                    }
                }
                .environment(appState)
            }
            .onChange(of: appState.isSignedIn) { _, signedIn in
                if signedIn && gate == .auth { gate = nil }
            }
    }
}

extension View {
    /// Presents AuthView / PaywallView locally (works inside the SOS fullScreenCover).
    func emergencyGate(_ gate: Binding<EmergencyGateSheet?>) -> some View {
        modifier(EmergencyGateModifier(gate: gate))
    }
}

// MARK: - SMS composer

/// Wraps MFMessageComposeViewController (pre-filled SMS to the emergency contacts).
struct EmergencyMessageComposer: UIViewControllerRepresentable {
    let recipients: [String]
    let body: String
    var onFinish: () -> Void

    static var canSendText: Bool { MFMessageComposeViewController.canSendText() }

    func makeUIViewController(context: Context) -> MFMessageComposeViewController {
        let vc = MFMessageComposeViewController()
        vc.messageComposeDelegate = context.coordinator
        vc.recipients = recipients
        vc.body = body
        return vc
    }

    func updateUIViewController(_ uiViewController: MFMessageComposeViewController, context: Context) {}

    func makeCoordinator() -> Coordinator { Coordinator(onFinish: onFinish) }

    final class Coordinator: NSObject, MFMessageComposeViewControllerDelegate {
        let onFinish: () -> Void
        init(onFinish: @escaping () -> Void) { self.onFinish = onFinish }

        func messageComposeViewController(_ controller: MFMessageComposeViewController,
                                          didFinishWith result: MessageComposeResult) {
            onFinish()
        }
    }
}

/// Item for `.sheet(item:)` that opens the SMS composer.
struct EmergencySMSDraft: Identifiable {
    let id = UUID()
    let recipients: [String]
    let body: String
}

// MARK: - Contact picker

/// What we take from a contact picked in the phone's address book.
struct EmergencyPickedContact {
    var fullName: String
    var phone: String
    var email: String
}

/// Presents CNContactPickerViewController from a hidden host controller
/// (wrapping the picker directly in a SwiftUI sheet shows a blank sheet).
/// The picker runs out of process: no Contacts permission prompt is needed.
struct EmergencyContactPickerPresenter: UIViewControllerRepresentable {
    @Binding var isPresented: Bool
    var onPick: (EmergencyPickedContact) -> Void

    func makeUIViewController(context: Context) -> UIViewController {
        UIViewController()
    }

    func updateUIViewController(_ host: UIViewController, context: Context) {
        context.coordinator.parent = self
        guard isPresented, !context.coordinator.isShowing else { return }
        context.coordinator.isShowing = true
        let picker = CNContactPickerViewController()
        picker.delegate = context.coordinator
        picker.displayedPropertyKeys = [CNContactPhoneNumbersKey, CNContactEmailAddressesKey]
        picker.predicateForEnablingContact = NSPredicate(format: "phoneNumbers.@count > 0")
        DispatchQueue.main.async {
            host.present(picker, animated: true)
        }
    }

    func makeCoordinator() -> Coordinator { Coordinator(parent: self) }

    final class Coordinator: NSObject, CNContactPickerDelegate {
        var parent: EmergencyContactPickerPresenter
        var isShowing = false
        init(parent: EmergencyContactPickerPresenter) { self.parent = parent }

        func contactPicker(_ picker: CNContactPickerViewController, didSelect contact: CNContact) {
            isShowing = false
            parent.isPresented = false
            parent.onPick(Self.extract(contact))
        }

        func contactPickerDidCancel(_ picker: CNContactPickerViewController) {
            isShowing = false
            parent.isPresented = false
        }

        private static func extract(_ contact: CNContact) -> EmergencyPickedContact {
            let name = [contact.givenName, contact.familyName]
                .filter { !$0.isEmpty }
                .joined(separator: " ")
            let mobileLabels: Set<String> = [CNLabelPhoneNumberMobile, CNLabelPhoneNumberiPhone, CNLabelPhoneNumberMain]
            let phones = contact.phoneNumbers
            let preferred = phones.first { mobileLabels.contains($0.label ?? "") } ?? phones.first
            let email = contact.emailAddresses.first.map { $0.value as String } ?? ""
            return EmergencyPickedContact(
                fullName: name.isEmpty ? contact.organizationName : name,
                phone: preferred?.value.stringValue ?? "",
                email: email
            )
        }
    }
}

// MARK: - Sharing notes

/// Shown while a location is being shared: what the user must do so it keeps working.
struct EmergencyKeepOpenNotice: View {
    let locator: EmergencyLocationManager

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            Label("Ține Alpora deschisă în fundal. Poți bloca ecranul sau folosi alte aplicații, dar nu o închide din lista de aplicații recente: locația nu s-ar mai trimite.", systemImage: "exclamationmark.shield.fill")
                .font(.caption.weight(.semibold))
            if locator.notificationsAllowed {
                Text("Dacă Alpora se oprește, primești o notificare în aproximativ 10 minute.")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }
            if !problems.isEmpty {
                ForEach(problems, id: \.self) { problem in
                    Label(problem, systemImage: "exclamationmark.triangle.fill")
                        .font(.caption)
                        .foregroundStyle(Brand.warning)
                }
                EmergencySettingsButton()
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(10)
        .background(Brand.warning.opacity(0.12), in: RoundedRectangle(cornerRadius: 10, style: .continuous))
    }

    private var problems: [String] {
        var list: [String] = []
        if locator.isReducedAccuracy {
            list.append("Locația precisă e oprită: poziția trimisă poate fi greșită cu câțiva kilometri. Pornește „Locație precisă”.")
        }
        if locator.authorizationStatus == .authorizedWhenInUse {
            list.append("Alege accesul la locație „Întotdeauna”, ca iOS să poată încerca să repornească trimiterea dacă oprește aplicația.")
        }
        if UIApplication.shared.backgroundRefreshStatus != .available {
            list.append("Pornește actualizarea aplicațiilor în fundal (Background App Refresh) pentru Alpora.")
        }
        if !locator.notificationsAllowed {
            list.append("Permite notificările, ca să te putem anunța dacă Alpora se oprește.")
        }
        return list
    }
}

/// After a stop that has not reached the server yet.
struct EmergencyPendingStopNote: View {
    /// "Contactele" or "Prietenii".
    let people: String

    var body: some View {
        Label("Oprită pe telefon. \(people) vor vedea oprirea când revine semnalul și pot primi o alertă până atunci.", systemImage: "clock.arrow.circlepath")
            .font(.caption.weight(.semibold))
            .foregroundStyle(Brand.warning)
    }
}

/// A short explanation with "Reîncearcă", for data that could not be loaded.
struct EmergencyRetryRow: View {
    let text: String
    let retry: () async -> Void
    @State private var isRetrying = false

    init(text: String, retry: @escaping () async -> Void) {
        self.text = text
        self.retry = retry
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            Text(text)
                .font(.subheadline)
                .foregroundStyle(.secondary)
            Button {
                Task {
                    isRetrying = true
                    await retry()
                    isRetrying = false
                }
            } label: {
                HStack {
                    if isRetrying { ProgressView() }
                    Text("Reîncearcă")
                }
                .frame(maxWidth: .infinity)
            }
            .buttonStyle(.bordered)
            .disabled(isRetrying)
        }
    }
}

struct EmergencySettingsButton: View {
    @Environment(\.openURL) private var openURL

    var body: some View {
        Button {
            if let url = EmergencySystemLinks.settings { openURL(url) }
        } label: {
            Label("Deschide Setările", systemImage: "gear")
        }
        .buttonStyle(.bordered)
    }
}

// MARK: - Small shared UI pieces

/// Small stat tile: value on top, caption below.
struct EmergencyStatTile: View {
    let value: String
    let caption: String

    var body: some View {
        VStack(alignment: .leading, spacing: 2) {
            Text(value)
                .font(.subheadline.weight(.heavy))
                .monospacedDigit()
                .lineLimit(1)
                .minimumScaleFactor(0.7)
            Text(caption.uppercased())
                .font(.caption2.weight(.bold))
                .foregroundStyle(.secondary)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(12)
        .background(Color(UIColor.tertiarySystemGroupedBackground), in: RoundedRectangle(cornerRadius: 12, style: .continuous))
    }
}

/// Circle with initials, used for contacts and friends.
struct EmergencyInitialsBadge: View {
    let initials: String
    var color: Color = Brand.primary
    var size: CGFloat = 36

    var body: some View {
        Text(initials)
            .font(.system(size: size * 0.36, weight: .bold))
            .foregroundStyle(color)
            .frame(width: size, height: size)
            .background(color.opacity(0.12), in: Circle())
    }
}

enum EmergencySystemLinks {
    static func call(_ number: String) -> URL? {
        let digits = number.filter { $0.isNumber || $0 == "+" }
        return URL(string: "tel://\(digits)")
    }

    static var settings: URL? { URL(string: UIApplication.openSettingsURLString) }
}
