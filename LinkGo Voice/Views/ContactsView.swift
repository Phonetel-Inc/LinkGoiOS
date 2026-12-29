import SwiftUI

struct ContactsView: View {
    @EnvironmentObject var appState: LinkGoViewModel
    @State private var searchText = ""
    @State private var showAddSheet = false
    @State private var editingContact: LinkGoContact? = nil
    @State private var showImportSheet = false
    @State private var isSyncing = false

    private var filteredContacts: [LinkGoContact] {
        let sorted = appState.sortedContacts
        let q = searchText.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !q.isEmpty else { return sorted }
        return sorted.filter {
            $0.name.localizedCaseInsensitiveContains(q)
            || $0.number.localizedCaseInsensitiveContains(q)
            || $0.note.localizedCaseInsensitiveContains(q)
        }
    }

    var body: some View {
        NavigationStack {
            List {
                // Auto-Sync & Import Card
                Section {
                    Toggle(isOn: $appState.syncPhoneContactsEnabled) {
                        VStack(alignment: .leading, spacing: 2) {
                            Text("Auto-Sync iPhone Contacts")
                                .font(.subheadline.weight(.semibold))
                            Text("Keep your Link*Go* directory updated with new or edited phone contacts.")
                                .font(.caption)
                                .foregroundStyle(.secondary)
                        }
                    }
                    .tint(Color("LinkPrimary"))
                    .onChange(of: appState.syncPhoneContactsEnabled) { _, enabled in
                        if enabled {
                            Task {
                                isSyncing = true
                                await appState.syncPhoneContactsNow()
                                isSyncing = false
                            }
                        }
                    }

                    HStack(spacing: 12) {
                        Button {
                            showImportSheet = true
                        } label: {
                            Label("Import Selected", systemImage: "person.crop.circle.badge.plus")
                                .font(.subheadline.weight(.semibold))
                        }
                        .buttonStyle(.bordered)
                        .tint(Color("LinkPrimary"))

                        if appState.syncPhoneContactsEnabled {
                            Button {
                                Task {
                                    isSyncing = true
                                    await appState.syncPhoneContactsNow()
                                    isSyncing = false
                                }
                            } label: {
                                if isSyncing {
                                    ProgressView()
                                        .controlSize(.small)
                                } else {
                                    Label("Sync Now", systemImage: "arrow.triangle.2.circlepath")
                                        .font(.subheadline.weight(.semibold))
                                }
                            }
                            .buttonStyle(.bordered)
                            .disabled(isSyncing)
                        }
                    }
                }

                // Contacts List
                Section {
                    if filteredContacts.isEmpty {
                        ContentUnavailableView(
                            searchText.isEmpty ? "No LinkGo Contacts" : "No Matching Contacts",
                            systemImage: "person.crop.circle.badge.plus",
                            description: Text(searchText.isEmpty
                                ? "Add LinkGo contacts manually or import from your iPhone address book."
                                : "Try a different name, number, or note.")
                        )
                    } else {
                        ForEach(filteredContacts) { contact in
                            HStack(spacing: 12) {
                                ZStack {
                                    Circle()
                                        .fill(contact.isFavorite ? Color("LinkTertiary").opacity(0.18) : Color("LinkPrimary").opacity(0.16))
                                        .frame(width: 40, height: 40)
                                    Text(String(contact.name.prefix(1)).uppercased())
                                        .font(.headline.weight(.bold))
                                        .foregroundStyle(contact.isFavorite ? Color("LinkTertiary") : Color("LinkPrimary"))
                                }

                                VStack(alignment: .leading, spacing: 2) {
                                    HStack(spacing: 5) {
                                        Text(contact.name)
                                            .font(.body.weight(.semibold))
                                        if contact.isFavorite {
                                            Image(systemName: "star.fill")
                                                .font(.caption2)
                                                .foregroundStyle(Color("LinkTertiary"))
                                        }
                                    }
                                    Text(contact.number)
                                        .font(.caption)
                                        .foregroundStyle(.secondary)
                                    if !contact.note.isEmpty {
                                        Text(contact.note)
                                            .font(.caption2)
                                            .foregroundStyle(.tertiary)
                                            .lineLimit(1)
                                    }
                                }

                                Spacer()

                                Button {
                                    appState.toggleFavoriteContact(id: contact.id)
                                } label: {
                                    Image(systemName: contact.isFavorite ? "star.fill" : "star")
                                        .foregroundStyle(contact.isFavorite ? Color("LinkTertiary") : .secondary)
                                        .padding(6)
                                }
                                .buttonStyle(.plain)

                                Button {
                                    appState.placeCall(rawInput: contact.number)
                                } label: {
                                    Image(systemName: "phone.fill")
                                        .foregroundStyle(.white)
                                        .frame(width: 34, height: 34)
                                        .background(Color("CallAcceptGreen"))
                                        .clipShape(Circle())
                                }
                                .buttonStyle(.plain)
                            }
                            .contentShape(Rectangle())
                            .onTapGesture {
                                editingContact = contact
                            }
                            .swipeActions(edge: .trailing) {
                                Button(role: .destructive) {
                                    appState.deleteContact(id: contact.id)
                                } label: {
                                    Label("Delete", systemImage: "trash")
                                }
                                Button {
                                    editingContact = contact
                                } label: {
                                    Label("Edit", systemImage: "pencil")
                                }
                                .tint(Color("LinkPrimary"))
                            }
                        }
                    }
                } header: {
                    Text("Directory (\(filteredContacts.count))")
                }
            }
            .listStyle(.insetGrouped)
            .searchable(text: $searchText, prompt: "Search name, number, or note")
            .navigationTitle("Contacts")
            .toolbar {
                ToolbarItem(placement: .topBarLeading) {
                    Button {
                        showImportSheet = true
                    } label: {
                        Label("Import", systemImage: "square.and.arrow.down")
                    }
                }
                ToolbarItem(placement: .topBarTrailing) {
                    Button {
                        showAddSheet = true
                    } label: {
                        Image(systemName: "plus")
                    }
                }
            }
            .sheet(isPresented: $showAddSheet) {
                ContactEditorSheet(existing: nil) { saved in
                    appState.upsertContact(saved)
                }
            }
            .sheet(item: $editingContact) { contact in
                ContactEditorSheet(existing: contact) { saved in
                    appState.upsertContact(saved)
                }
            }
            .sheet(isPresented: $showImportSheet) {
                DeviceContactImportSheetView()
            }
        }
    }
}

struct ContactEditorSheet: View {
    let existing: LinkGoContact?
    var prefillNumber: String = ""
    var prefillName: String = ""
    let onSave: (LinkGoContact) -> Void

    @Environment(\.dismiss) private var dismiss

    @State private var name: String = ""
    @State private var number: String = ""
    @State private var note: String = ""
    @State private var isFavorite: Bool = false

    var body: some View {
        NavigationStack {
            Form {
                Section("Contact Details") {
                    TextField("Full Name", text: $name)
                    TextField("Phone Number or SIP Extension", text: $number)
                        .keyboardType(.phonePad)
                    TextField("Note (Optional)", text: $note)
                    Toggle("Favorite (pin to top)", isOn: $isFavorite)
                        .tint(Color("LinkTertiary"))
                }
            }
            .navigationTitle(existing == nil ? "New Contact" : "Edit Contact")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("Cancel") { dismiss() }
                }
                ToolbarItem(placement: .confirmationAction) {
                    Button("Save") {
                        let contact = LinkGoContact(
                            id: existing?.id ?? UUID(),
                            name: name.trimmingCharacters(in: .whitespacesAndNewlines),
                            number: number.trimmingCharacters(in: .whitespacesAndNewlines),
                            note: note.trimmingCharacters(in: .whitespacesAndNewlines),
                            isFavorite: isFavorite,
                            deviceContactKey: existing?.deviceContactKey,
                            createdAt: existing?.createdAt ?? Date()
                        )
                        onSave(contact)
                        dismiss()
                    }
                    .disabled(
                        name.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
                        || number.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
                    )
                }
            }
            .onAppear {
                if let existing = existing {
                    name = existing.name
                    number = existing.number
                    note = existing.note
                    isFavorite = existing.isFavorite
                } else {
                    name = prefillName
                    number = prefillNumber
                }
            }
        }
    }
}
