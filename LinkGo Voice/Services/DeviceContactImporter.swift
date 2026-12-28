import Foundation
import Contacts

struct DevicePhoneContactEntry: Identifiable, Hashable {
    let id: String
    let contactIdentifier: String
    let name: String
    let number: String
    let label: String

    var canonicalKey: String {
        DeviceContactImporter.canonicalPhoneKey(number)
    }

    var syncKey: String {
        "\(contactIdentifier)::\(canonicalKey)"
    }
}

enum DeviceContactImporter {
    static func authorizationStatus() -> CNAuthorizationStatus {
        CNContactStore.authorizationStatus(for: .contacts)
    }

    static func requestAccess() async -> Bool {
        let store = CNContactStore()
        let status = CNContactStore.authorizationStatus(for: .contacts)
        switch status {
        case .authorized, .limited:
            return true
        case .notDetermined:
            return await withCheckedContinuation { continuation in
                store.requestAccess(for: .contacts) { granted, _ in
                    continuation.resume(returning: granted)
                }
            }
        case .denied, .restricted:
            return false
        @unknown default:
            return false
        }
    }

    static func fetchDeviceContacts() async throws -> [DevicePhoneContactEntry] {
        try await Task.detached(priority: .userInitiated) {
            let store = CNContactStore()
            let keys: [CNKeyDescriptor] = [
                CNContactIdentifierKey as CNKeyDescriptor,
                CNContactGivenNameKey as CNKeyDescriptor,
                CNContactFamilyNameKey as CNKeyDescriptor,
                CNContactOrganizationNameKey as CNKeyDescriptor,
                CNContactPhoneNumbersKey as CNKeyDescriptor
            ]
            let request = CNContactFetchRequest(keysToFetch: keys)
            request.sortOrder = .givenName

            var entries: [DevicePhoneContactEntry] = []
            var seenKeys = Set<String>()

            try store.enumerateContacts(with: request) { contact, _ in
                let fullName = [contact.givenName, contact.familyName]
                    .map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }
                    .filter { !$0.isEmpty }
                    .joined(separator: " ")
                let displayName = fullName.isEmpty ? contact.organizationName.trimmingCharacters(in: .whitespacesAndNewlines) : fullName

                for phone in contact.phoneNumbers {
                    let rawNumber = phone.value.stringValue.trimmingCharacters(in: .whitespacesAndNewlines)
                    guard !rawNumber.isEmpty else { continue }
                    let phoneKey = canonicalPhoneKey(rawNumber)
                    guard !phoneKey.isEmpty else { continue }

                    let dedupeId = "\(contact.identifier)|\(phoneKey)"
                    guard seenKeys.insert(dedupeId).inserted else { continue }

                    let label = CNLabeledValue<NSString>.localizedString(forLabel: phone.label ?? "")
                    entries.append(DevicePhoneContactEntry(
                        id: dedupeId,
                        contactIdentifier: contact.identifier,
                        name: displayName.isEmpty ? rawNumber : displayName,
                        number: rawNumber,
                        label: label.isEmpty ? "Phone" : label
                    ))
                }
            }

            return entries.sorted { $0.name.localizedCaseInsensitiveCompare($1.name) == .orderedAscending }
        }.value
    }

    /// Canonical phone number key used for deduplication and caller-ID lookup (matches last 10 digits for NANP).
    static func canonicalPhoneKey(_ input: String) -> String {
        let trimmed = input.trimmingCharacters(in: .whitespacesAndNewlines)
        if trimmed.contains("@") {
            let user = trimmed
                .replacingOccurrences(of: "sips:", with: "", options: [.caseInsensitive, .anchored])
                .replacingOccurrences(of: "sip:", with: "", options: [.caseInsensitive, .anchored])
                .split(separator: "@", maxSplits: 1)
                .first
                .map(String.init) ?? trimmed
            let digits = user.filter(\.isNumber)
            if digits.count >= 7 {
                return digits.count == 11 && digits.hasPrefix("1") ? String(digits.dropFirst()) : digits
            }
            return user.lowercased()
        }
        let digits = trimmed.filter(\.isNumber)
        if digits.count == 11 && digits.hasPrefix("1") {
            return String(digits.dropFirst())
        }
        return digits.isEmpty ? trimmed.lowercased() : digits
    }
}
