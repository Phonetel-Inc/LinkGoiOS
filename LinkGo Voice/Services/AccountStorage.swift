import Foundation

protocol CredentialStorage {
    func savePassword(_ password: String, for id: UUID) throws
    func loadPassword(for id: UUID) throws -> String?
    func deletePassword(for id: UUID) throws
}

/// Commit redacted account metadata only after the credential operation succeeds.
struct AccountStorage {
    let defaults: UserDefaults
    let credentials: any CredentialStorage
    private let key = "linkgo_accounts_v2"
    private let legacyKey = "linkgo_accounts_v1"

    private struct ManagedCredentials: Codable {
        let login: ManagedLoginRecord
        let pairing: ManagedPairing

        struct ManagedLoginRecord: Codable {
            let host, username, auth, password: String
            let port: Int
        }

        func matches(_ account: SipAccountConfig) -> Bool {
            pairing.valid && pairing.user == account.managedLine && login.host == account.domain &&
                login.username == account.username && login.auth == account.effectiveAuthUser &&
                login.port == account.port && !login.password.isEmpty
        }
    }

    private func metadata(_ accounts: [SipAccountConfig]) throws -> Data {
        try JSONEncoder().encode(accounts.map { account in
            var copy = account
            copy.password = ""
            copy.managedSecret = nil
            return copy
        })
    }

    func load() throws -> (accounts: [SipAccountConfig], unavailable: Set<UUID>) {
        let decoder = JSONDecoder()
        if let data = defaults.data(forKey: key) {
            var accounts = try decoder.decode([SipAccountConfig].self, from: data)
            var unavailable = Set<UUID>()
            for index in accounts.indices {
                let id = accounts[index].id
                accounts[index].password = ""
                accounts[index].managedSecret = nil
                guard let password = try? credentials.loadPassword(for: id) else {
                    unavailable.insert(id)
                    continue
                }
                if accounts[index].managedLine != nil {
                    guard let stored = try? decoder.decode(ManagedCredentials.self, from: Data(password.utf8)),
                          stored.matches(accounts[index]) else {
                        unavailable.insert(id)
                        continue
                    }
                    accounts[index].password = stored.login.password
                    accounts[index].managedSecret = stored.pairing.secret
                } else {
                    accounts[index].password = password
                }
            }
            return (accounts, unavailable)
        }
        guard let legacy = defaults.data(forKey: legacyKey) else { return ([], []) }
        let accounts = try decoder.decode([SipAccountConfig].self, from: legacy)
        let data = try metadata(accounts)
        for account in accounts {
            try credentials.savePassword(account.password, for: account.id)
        }
        defaults.set(data, forKey: key)
        defaults.removeObject(forKey: legacyKey)
        return (accounts, [])
    }

    func save(_ account: SipAccountConfig, in accounts: [SipAccountConfig]) throws -> [SipAccountConfig] {
        var updated = accounts.filter { $0.id != account.id }
        for index in updated.indices { updated[index].isActive = false }
        var selected = account
        selected.isActive = true
        updated.insert(selected, at: accounts.firstIndex { $0.id == account.id } ?? updated.endIndex)
        let data = try metadata(updated)
        var value = selected.password
        if let line = selected.managedLine {
            let stored = ManagedCredentials(
                login: .init(host: selected.domain, username: selected.username, auth: selected.effectiveAuthUser,
                             password: selected.password, port: selected.port),
                pairing: .init(user: line, secret: selected.managedSecret ?? ""))
            guard stored.matches(selected), ManagedLogin(selected) != nil else { throw CocoaError(.coderInvalidValue) }
            value = String(decoding: try JSONEncoder().encode(stored), as: UTF8.self)
        }
        try credentials.savePassword(value, for: selected.id)
        defaults.set(data, forKey: key)
        return updated
    }

    func commit(_ accounts: [SipAccountConfig], deleting id: UUID? = nil) throws {
        let data = try metadata(accounts)
        if let id { try credentials.deletePassword(for: id) }
        defaults.set(data, forKey: key)
    }
}
