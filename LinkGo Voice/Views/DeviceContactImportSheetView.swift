import SwiftUI
import UIKit

struct DeviceContactImportSheetView: View {
    @EnvironmentObject var appState: LinkGoViewModel
    @Environment(\.dismiss) private var dismiss

    @State private var deviceContacts: [DevicePhoneContactEntry] = []
    @State private var selectedIds: Set<String> = []
    @State private var searchText: String = ""
    @State private var keepSynced: Bool = false
    @State private var isLoading: Bool = true
    @State private var permissionDenied: Bool = false
    @State private var errorMessage: String? = nil

    private var existingCanonicalKeys: Set<String> {
        Set(appState.contacts.map { DeviceContactImporter.canonicalPhoneKey($0.number) })
    }

    private var filteredEntries: [DevicePhoneContactEntry] {
        let q = searchText.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !q.isEmpty else { return deviceContacts }
        return deviceContacts.filter {
            $0.name.localizedCaseInsensitiveContains(q) || $0.number.localizedCaseInsensitiveContains(q)
        }
    }

    private var importableFiltered: [DevicePhoneContactEntry] {
        filteredEntries.filter { !existingCanonicalKeys.contains($0.canonicalKey) }
    }

    var body: some View {
        NavigationStack {
            Group {
                if isLoading {
                    VStack(spacing: 12) {
                        ProgressView()
                        Text("Loading iPhone contacts...")
                            .font(.subheadline)
                            .foregroundStyle(.secondary)
                    }
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
                } else if permissionDenied {
                    ContentUnavailableView {
                        Label("Contacts Permission Needed", systemImage: "person.crop.circle.badge.exclamationmark")
                    } description: {
                        Text("Allow Contacts access in iOS Settings to import or sync contacts into your Link*Go* Voice directory.")
                    } actions: {
                        Button("Open iOS Settings") {
                            if let url = URL(string: UIApplication.openSettingsURLString) {
                                UIApplication.shared.open(url)
                            }
                        }
                        .buttonStyle(.borderedProminent)
                    }
                } else if let errorMessage = errorMessage {
                    ContentUnavailableView("Unable to Load Contacts", systemImage: "exclamationmark.triangle", description: Text(errorMessage))
                } else {
                    VStack(spacing: 0) {
                        VStack(spacing: 10) {
                            HStack {
                                Button(selectedIds.count == importableFiltered.count && !importableFiltered.isEmpty ? "Deselect All" : "Select All New (\(importableFiltered.count))") {
                                    if selectedIds.count == importableFiltered.count && !importableFiltered.isEmpty {
                                        selectedIds.removeAll()
                                    } else {
                                        selectedIds = Set(importableFiltered.map(\.id))
                                    }
                                }
                                .font(.subheadline.weight(.semibold))
                                .foregroundStyle(Color("LinkPrimary"))

                                Spacer()

                                Text("\(selectedIds.count) selected")
                                    .font(.caption)
                                    .foregroundStyle(.secondary)
                            }

                            Toggle("Keep phone contacts auto-synced", isOn: $keepSynced)
                                .font(.subheadline)
                                .tint(Color("LinkPrimary"))
                        }
                        .padding(.horizontal)
                        .padding(.vertical, 10)
                        .background(Color(.secondarySystemGroupedBackground))

                        List(filteredEntries) { entry in
                            let alreadyAdded = existingCanonicalKeys.contains(entry.canonicalKey)
                            let isSelected = selectedIds.contains(entry.id)

                            Button {
                                guard !alreadyAdded else { return }
                                if isSelected {
                                    selectedIds.remove(entry.id)
                                } else {
                                    selectedIds.insert(entry.id)
                                }
                            } label: {
                                HStack(spacing: 12) {
                                    Image(systemName: alreadyAdded ? "checkmark.circle.fill" : (isSelected ? "checkmark.circle.fill" : "circle"))
                                        .foregroundStyle(alreadyAdded ? .secondary : (isSelected ? Color("LinkPrimary") : .secondary))
                                        .font(.title3)

                                    VStack(alignment: .leading, spacing: 2) {
                                        Text(entry.name)
                                            .font(.body.weight(.semibold))
                                            .foregroundStyle(alreadyAdded ? .secondary : .primary)
                                        HStack(spacing: 6) {
                                            Text(entry.number)
                                                .font(.caption)
                                                .foregroundStyle(.secondary)
                                            Text("· \(entry.label)")
                                                .font(.caption2)
                                                .foregroundStyle(.tertiary)
                                        }
                                    }

                                    Spacer()

                                    if alreadyAdded {
                                        Text("Added")
                                            .font(.caption2.weight(.semibold))
                                            .padding(.horizontal, 8)
                                            .padding(.vertical, 3)
                                            .background(Color(.tertiarySystemFill))
                                            .foregroundStyle(.secondary)
                                            .clipShape(Capsule())
                                    }
                                }
                            }
                            .buttonStyle(.plain)
                        }
                        .listStyle(.plain)

                        // Bottom action bar
                        HStack(spacing: 12) {
                            Button {
                                let chosen = deviceContacts.filter { selectedIds.contains($0.id) }
                                let added = appState.importDeviceContacts(chosen, keepSynced: keepSynced)
                                appState.showBanner("Imported \(added) contact\(added == 1 ? "" : "s")")
                                dismiss()
                            } label: {
                                Text(selectedIds.isEmpty ? "Select Contacts to Import" : "Import Selected (\(selectedIds.count))")
                                    .font(.headline)
                                    .frame(maxWidth: .infinity)
                                    .padding(.vertical, 12)
                            }
                            .buttonStyle(.borderedProminent)
                            .tint(Color("LinkPrimary"))
                            .disabled(selectedIds.isEmpty)
                        }
                        .padding()
                        .background(.ultraThinMaterial)
                    }
                }
            }
            .searchable(text: $searchText, prompt: "Search iPhone contacts")
            .navigationTitle("Import Phone Contacts")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("Close") { dismiss() }
                }
            }
            .task {
                keepSynced = appState.syncPhoneContactsEnabled
                await loadContacts()
            }
        }
    }

    private func loadContacts() async {
        isLoading = true
        let granted = await DeviceContactImporter.requestAccess()
        guard granted else {
            permissionDenied = true
            isLoading = false
            return
        }
        do {
            deviceContacts = try await DeviceContactImporter.fetchDeviceContacts()
        } catch {
            errorMessage = error.localizedDescription
        }
        isLoading = false
    }
}
