import ReporterCore
import SwiftUI

@main
struct NanoReporterApp: App {
    var body: some Scene {
        WindowGroup { ReporterView() }
    }
}

struct ReporterView: View {
    @State private var service = ArcGIS()
    @State private var types = ReportType.bundled
    @State private var catalogUnavailable = false
    @State private var outbox: Outbox?
    @State private var item: Outbox.Item?
    @State private var error: String?
    @State private var sending = false
    @State private var confirmingDiscard = false
    @State private var path: [ReportType] = []
    @State private var contact: Contact?
    @StateObject private var location = ReportLocationProvider()
    private let contactStore = ContactStore()

    var body: some View {
        NavigationStack(path: $path) {
            Group {
                if let item {
                    savedReport(item)
                } else if outbox != nil {
                    List {
                        Section("Contact") { contactLink }
                        if catalogUnavailable {
                            Text("Using bundled report types.").font(.footnote)
                        }
                        ForEach(Category.allCases, id: \.self) { category in
                            let options = types.filter { $0.category == category }
                            if !options.isEmpty {
                                Section(category.rawValue) {
                                    ForEach(options) { type in NavigationLink(type.name, value: type) }
                                }
                            }
                        }
                    }
                } else {
                    List { Button("Open Saved Reports", action: openOutbox) }
                }
            }
            .navigationTitle("NanoReporter")
            .navigationDestination(for: ReportType.self) { type in
                ComposeView(type: type, contact: contact, location: location, sending: sending,
                            contactLink: { contactLink }, onSubmit: saveAndSend)
            }
        }
        .task {
            if outbox == nil { openOutbox() }
            do {
                contact = try contactStore.load()
            } catch {
                self.error = error.localizedDescription
            }
            do {
                types = try await service.reportTypes()
                catalogUnavailable = false
            } catch {
                if !Task.isCancelled { catalogUnavailable = true }
            }
        }
        .alert("NanoReporter", isPresented: Binding(
            get: { error != nil }, set: { if !$0 { error = nil } }
        )) {
            Button("OK") { error = nil }
        } message: {
            Text(error ?? "")
        }
        .confirmationDialog("Delete this saved report?", isPresented: $confirmingDiscard) {
            Button("Delete", role: .destructive, action: discard)
        }
    }

    private func savedReport(_ item: Outbox.Item) -> some View {
        List {
            ReportSummary(report: item.report)
            if sending {
                ProgressView("Submitting")
            } else {
                switch item.delivery {
                case .pending:
                    Text("Saved on this watch.")
                    if contact?.normalized == nil { contactLink }
                    Button("Retry Submission") { Task { await retry() } }
                        .disabled(contact?.normalized == nil)
                    Button("Delete Report", role: .destructive) { confirmingDiscard = true }
                case .uncertain:
                    Text(ReporterError.uncertain.localizedDescription)
                    Button("Delete Report", role: .destructive) { confirmingDiscard = true }
                case .sent(let id):
                    Label("Submitted", systemImage: "checkmark.circle")
                    Text("Object ID: \(id)")
                    Button("Done", action: discard)
                }
            }
        }
    }

    private var contactLink: some View {
        NavigationLink {
            ContactView(store: contactStore, contact: contact ?? Contact()) { contact = $0 }
        } label: {
            if let saved = contact?.normalized {
                Text("\(saved.firstName) \(saved.lastName)")
            } else {
                Label("Add Contact Info", systemImage: "person.crop.circle.badge.exclamationmark")
            }
        }
    }

    private func openOutbox() {
        do {
            let directory = try FileManager.default.url(for: .applicationSupportDirectory, in: .userDomainMask,
                                                        appropriateFor: nil, create: true)
            let store = try Outbox(file: directory.appendingPathComponent("report.json"), service: service)
            outbox = store
            item = store.item
            if store.discardedOutOfArea {
                error = "A saved report outside the 10-mile Louisville area was discarded without sending."
            }
        } catch {
            self.error = "Could not open saved reports: \(error.localizedDescription)"
        }
    }

    private func saveAndSend(_ report: Report) {
        guard let outbox, !sending else { return }
        guard let contact = contact?.normalized else {
            error = ReporterError.invalidContact.localizedDescription
            return
        }
        sending = true
        Task {
            defer {
                item = outbox.item
                sending = false
            }
            do {
                let fix = try await location.freshFix()
                try outbox.save(report, currentFix: fix)
                item = outbox.item
                path.removeAll()
                try await outbox.send(contact: contact, currentFix: fix)
            } catch {
                self.error = error.localizedDescription
            }
        }
    }

    private func retry() async {
        guard let outbox, !sending else { return }
        sending = true
        defer {
            item = outbox.item
            sending = false
        }
        do {
            let fix = try await location.freshFix()
            try await outbox.send(contact: contact ?? Contact(), currentFix: fix)
        } catch {
            self.error = error.localizedDescription
        }
    }

    private func discard() {
        do {
            try outbox?.discard()
            item = outbox?.item
        } catch {
            self.error = error.localizedDescription
        }
    }
}

private struct ComposeView<ContactLink: View>: View {
    let type: ReportType
    let contact: Contact?
    @ObservedObject var location: ReportLocationProvider
    let sending: Bool
    @ViewBuilder let contactLink: () -> ContactLink
    let onSubmit: (Report) -> Void
    @State private var details = ""
    @State private var reviewing = false

    private var report: Report? {
        guard let fix = location.fix else { return nil }
        return Report(type: type, location: ReportLocation(latitude: fix.latitude, longitude: fix.longitude,
                                                           address: location.address.trimmingCharacters(in: .whitespacesAndNewlines)),
                      details: details)
    }

    var body: some View {
        List {
            Text(type.name)
            Section("Location") {
                if location.loading {
                    ProgressView("Finding location")
                } else {
                    if let problem = location.problem { Text(problem).font(.footnote) }
                    if location.fix != nil {
                        TextField("Street address", text: $location.address)
                    } else {
                        Button("Try Again") { Task { await location.locateReport() } }
                    }
                }
            }
            if location.fix != nil {
                Section("Details") {
                    TextField("Describe the problem", text: $details)
                    if details.utf16.count > 4000 { Text("Use at most 4,000 characters.").font(.footnote) }
                }
                Button("Review") { reviewing = true }
                    .disabled(location.loading || report?.isValid != true)
            }
        }
        .navigationTitle("New Report")
        .task { await location.locateReport() }
        .navigationDestination(isPresented: $reviewing) {
            if let report {
                List {
                    ReportSummary(report: report)
                    Section("Contact") {
                        contactLink()
                        if let saved = contact?.normalized {
                            Text(saved.phone)
                            Text(saved.email)
                        }
                    }
                    if sending {
                        ProgressView("Checking location")
                    } else {
                        Button("Submit Report") { onSubmit(report) }
                            .disabled(contact?.normalized == nil || !report.isValid)
                    }
                }
                .navigationTitle("Review")
            }
        }
    }
}

private struct ReportSummary: View {
    let report: Report

    var body: some View {
        Section(report.type.category.rawValue) {
            Text(report.type.name)
            Text(report.location.address)
            Text(report.details)
        }
    }
}

private struct ContactView: View {
    let store: ContactStore
    @State var contact: Contact
    let onSave: (Contact) -> Void
    @Environment(\.dismiss) private var dismiss
    @State private var error: String?

    var body: some View {
        List {
            TextField("First name", text: $contact.firstName).textContentType(.givenName)
            TextField("Last name", text: $contact.lastName).textContentType(.familyName)
            TextField("Phone", text: $contact.phone).textContentType(.telephoneNumber)
            TextField("Email", text: $contact.email).textContentType(.emailAddress)
            if let error { Text(error).font(.footnote) }
            Button("Save") {
                do {
                    try store.save(contact)
                    if let saved = contact.normalized { onSave(saved) }
                    dismiss()
                } catch {
                    self.error = error.localizedDescription
                }
            }
            .disabled(contact.normalized == nil)
        }
        .navigationTitle("Contact")
    }
}
