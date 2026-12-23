import SwiftUI

// MARK: - Emails

/// "Emailuri trimise": who received what and whether it arrived. The text of the emails
/// is only on the website.
struct AdminEmailsView: View {
    @State private var query = ""
    @State private var list = AdminList<AdminEmail>()

    var body: some View {
        AdminListView(
            list: list,
            emptyImage: "envelope",
            emptyTitle: "Niciun email",
            emptyMessage: query.isEmpty ? "Emailurile trimise de Alpora apar aici." : "Nu am găsit niciun email pentru această căutare."
        ) { email in
            AdminEmailRow(email: email)
        }
        .searchable(text: $query, placement: .navigationBarDrawer(displayMode: .always), prompt: "Caută după nume, adresă sau subiect")
        .autocorrectionDisabled()
        .textInputAutocapitalization(.never)
        .navigationTitle("Emailuri trimise")
        .task(id: query) {
            let search = query.trimmingCharacters(in: .whitespacesAndNewlines)
            if !search.isEmpty { try? await Task.sleep(for: .milliseconds(400)) }
            guard !Task.isCancelled else { return }
            await list.show(search) { offset, limit in
                try await AdminService.emails(search: search, offset: offset, limit: limit)
            }
        }
    }
}

private struct AdminEmailRow: View {
    let email: AdminEmail

    var body: some View {
        VStack(alignment: .leading, spacing: 4) {
            Text(email.title)
                .font(.subheadline.weight(.semibold))
                .lineLimit(2)
            Text(email.recipient)
                .font(.caption)
                .foregroundStyle(.secondary)
                .lineLimit(2)
            HStack {
                CommunityTag(text: email.statusLabel, color: email.statusColor)
                Spacer(minLength: 8)
                Text(AdminFormat.dateTime(email.queuedAt))
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }
            if let error = email.errorMessage, !error.isEmpty {
                Text(error)
                    .font(.caption)
                    .foregroundStyle(Brand.danger)
                    .textSelection(.enabled)
            }
        }
        .padding(.vertical, 2)
    }
}

// MARK: - Health check

/// "Verificare sistem": the automatic checks run by the server.
struct AdminHealthView: View {
    @State private var list = AdminList<AdminCheck>(pageSize: nil)

    var body: some View {
        AdminListView(
            list: list,
            emptyImage: "waveform.path.ecg",
            emptyTitle: "Niciun rezultat",
            emptyMessage: "Serverul nu a trimis nicio verificare.",
            note: summary
        ) { check in
            HStack(alignment: .top, spacing: 12) {
                Image(systemName: check.systemImage)
                    .foregroundStyle(check.color)
                    .accessibilityLabel(check.statusLabel)
                VStack(alignment: .leading, spacing: 2) {
                    Text(check.checkName).font(.subheadline.weight(.semibold))
                    if let detail = check.detail, !detail.isEmpty {
                        Text(detail).font(.caption).foregroundStyle(.secondary)
                    }
                }
            }
            .accessibilityElement(children: .combine)
        }
        .navigationTitle("Verificare sistem")
        .task {
            await list.show { _, _ in try await AdminService.healthCheck() }
        }
    }

    private var summary: String {
        let failed = list.items.filter(\.isFailed).count
        let warnings = list.items.filter(\.isWarning).count
        let time = AdminFormat.dateTime(list.loadedAt)
        if failed == 0 && warnings == 0 { return "Totul este în regulă. Verificat pe \(time)." }
        return "Erori: \(failed). Atenționări: \(warnings). Verificat pe \(time)."
    }
}
