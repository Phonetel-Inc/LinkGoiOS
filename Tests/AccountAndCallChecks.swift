import Foundation

private final class FakeKeychain: CredentialStorage {
    enum Failure: Error { case locked }
    var passwords: [UUID: String] = [:]
    var unavailable: UUID?
    var writes = 0
    func savePassword(_ password: String, for id: UUID) throws {
        guard unavailable != id else { throw Failure.locked }
        writes += 1
        passwords[id] = password
    }
    func deletePassword(for id: UUID) throws {
        guard unavailable != id else { throw Failure.locked }
        passwords[id] = nil
    }
    func loadPassword(for id: UUID) throws -> String? {
        guard unavailable != id else { throw Failure.locked }
        return passwords[id]
    }
}

@main struct AccountAndCallChecks {
    static func expectFailure(_ action: () throws -> Void) throws {
        do { try action(); preconditionFailure("Expected Keychain failure") }
        catch FakeKeychain.Failure.locked {}
    }

    static func main() throws {
        final class Leg {}
        let first = Leg(), second = Leg()
        let calls = CallOwnership<Leg>()
        precondition(calls.claim(first))
        let firstToken = calls.token
        precondition(!calls.claim(second))
        calls.release(second)
        precondition(calls.current === first && calls.token == firstToken)
        precondition(calls.claim(first) && calls.token == firstToken)
        calls.release(first)
        precondition(calls.claim(second) && calls.token != firstToken)
        calls.release(first)
        precondition(calls.current === second)
        print("Second call, duplicate event and late release checks passed")

        var outgoing = ActiveCallSession(id: UUID(), remoteUri: "sip:361@pbx.invalid",
            remoteDisplayName: "361", direction: .outbound, state: .ringing, startTime: Date())
        for isError in [false, true] {
            precondition(outgoing.outgoingFailureMessage(status: 480, isError: isError) == "Temporarily unavailable")
            for code in [486, 600] {
                precondition(outgoing.outgoingFailureMessage(status: code, isError: isError) == "Line busy")
            }
            precondition(outgoing.outgoingFailureMessage(status: 603, isError: isError) == "Call declined")
            precondition(outgoing.outgoingFailureMessage(status: 487, isError: isError) == nil)
        }
        precondition(outgoing.outgoingFailureMessage(status: 0, isError: false) == nil)
        precondition(outgoing.outgoingFailureMessage(status: 0, isError: true) == "Call failed")
        let incoming = ActiveCallSession(id: UUID(), remoteUri: outgoing.remoteUri,
            remoteDisplayName: "361", direction: .inbound, state: .incoming, startTime: Date())
        precondition(incoming.outgoingFailureMessage(status: 480, isError: true) == nil)
        outgoing.connectedTime = Date()
        precondition(outgoing.outgoingFailureMessage(status: 486, isError: true) == nil)
        print("Outgoing call result and cancellation checks passed")

        precondition(RtpTelemetry.meter(.nan) == 0 && RtpTelemetry.meter(-100) == 0)
        precondition(RtpTelemetry.meter(-30) == 0.5 && RtpTelemetry.meter(5) == 1)
        var media = CallMediaSummary()
        var stats = RtpTelemetry(packetsSent: 50, packetsReceived: 0, codec: "private", micLevel: 75)
        precondition(media.report(stats) == nil)
        media.sample(stats, output: .receiver)
        precondition(media.peakMic == 75 && media.peakPlayback == 0)
        stats.packetsReceived = 45
        stats.playbackLevel = 42
        stats.micLevel = 0
        media.sample(stats, output: .speaker)
        precondition(media.report(stats) == "Media TX=50 RX=45 lost=0 peakMic=75 peakPlayback=42 output=speaker samples=2")
        print("Isolated microphone and playback levels, packet totals and route checks passed")

        let suite = "LinkGoChecks." + UUID().uuidString
        let defaults = UserDefaults(suiteName: suite)!
        defer { defaults.removePersistentDomain(forName: suite) }
        let fake = FakeKeychain()
        let store = AccountStorage(defaults: defaults, credentials: fake)
        let a = SipAccountConfig(label: "Test", username: "361", password: "mock-first", domain: "pbx.invalid", isActive: true)
        let b = SipAccountConfig(label: "Other", username: "362", password: "mock-second", domain: "other.invalid")
        let legacy = "linkgo_accounts_v1", key = "linkgo_accounts_v2"
        let encoded = try JSONEncoder().encode([a,b])
        defaults.set(encoded, forKey: legacy)
        fake.unavailable = b.id
        try expectFailure { _ = try store.load() }
        precondition(defaults.data(forKey: legacy) == encoded && defaults.data(forKey: key) == nil)
        fake.unavailable = nil
        let migrated = try store.load()
        precondition(migrated.accounts == [a,b] && migrated.unavailable.isEmpty)
        let initial = defaults.data(forKey: key)!
        precondition(defaults.data(forKey: legacy) == nil)
        let redacted = try JSONDecoder().decode([SipAccountConfig].self, from: initial)
        precondition(redacted.allSatisfy { $0.password.isEmpty })
        fake.unavailable = b.id
        var edit = b
        edit.password = "mock-change"
        try expectFailure { _ = try store.save(edit, in: [a,b]) }
        try expectFailure { try store.commit([a], deleting: b.id) }
        precondition(defaults.data(forKey: key) == initial && fake.passwords[b.id] == b.password)
        let partial = try store.load()
        precondition(partial.accounts.first == a && partial.unavailable == [b.id])
        fake.unavailable = nil
        let writes = fake.writes
        let saved = try store.save(edit, in: [a,b])
        precondition(saved[1].isActive && !saved[0].isActive && fake.writes == writes + 1)
        let restored = try store.load()
        precondition(restored.accounts == saved && restored.unavailable.isEmpty)
        try store.commit([a], deleting: b.id)
        precondition(fake.passwords[b.id] == nil)
        fake.passwords[a.id] = nil
        let missing = try store.load()
        precondition(missing.unavailable == [a.id])
        print("Migration, redaction, failed write, failed delete, locked read, retry and missing credential checks passed")

        try verifyManaged(defaults: defaults, key: key)
    }

    static func verifyManaged(defaults: UserDefaults, key: String) throws {
        let pilot = SipAccountConfig(label: "Pilot", username: "362", password: String(repeating: "9", count: 48),
                                     domain: ManagedPairing.gatewayIPv4, port: 15061, transport: .tls, linkGoGateway: true)
        #if DEBUG
        let upgraded = pilot.connectionAccount
        precondition(upgraded.domain == "push.connectedlink.net" && upgraded.username == ManagedPairing.pilotID)
        precondition(upgraded.managedLine == upgraded.username && upgraded.password == pilot.password)
        precondition(upgraded.id == pilot.id && pilot.managedLine == nil && pilot.domain == ManagedPairing.gatewayIPv4)
        #else
        precondition(pilot.connectionAccount == pilot)
        #endif
        var other = pilot
        other.username = "360"
        precondition(other.connectionAccount == other)
        other = pilot
        other.linkGoGateway = nil
        precondition(other.connectionAccount == other)
        let fake = FakeKeychain()
        let store = AccountStorage(defaults: defaults, credentials: fake)
        var managed = SipAccountConfig(label: "A", username: "362", authUsername: "id362",
                                       password: "Test +&=#Phone!", domain: "192.0.2.1", port: 36060)
        var short = managed
        short.username = "9"
        precondition(ManagedLogin(short) != nil)
        short.password = " leading space"
        precondition(ManagedLogin(short) == nil)
        let login = try JSONEncoder().encode(ManagedLogin(managed)!)
        let fields = try JSONSerialization.jsonObject(with: login) as! [String:Any]
        precondition(Set(fields.keys) == ["extension", "auth", "password", "port", "host", "environment"])
        #if DEBUG
        precondition(fields["environment"] as? String == "sandbox")
        #else
        precondition(fields["environment"] as? String == "production")
        #endif
        precondition(fields["extension"] as? String == "362" && fields["port"] as? Int == 36060)
        precondition(fields["auth"] as? String == "id362" && fields["password"] as? String == managed.password)
        let originalQR = AccountQrCodec.encode(managed)
        let uid = "lg" + String(repeating: "a", count: 24)
        let secret = String(repeating: "b", count: 48)
        managed.managedLine = uid
        managed.managedSecret = secret
        let stored = try store.save(managed, in: [])
        let redacted = String(decoding: defaults.data(forKey: key)!, as: UTF8.self)
        precondition(!redacted.contains(secret) && !redacted.contains(managed.password))
        let reloaded = try store.load()
        precondition(reloaded.accounts == stored && reloaded.unavailable.isEmpty)
        let phone = reloaded.accounts[0].connectionAccount
        precondition(phone.username == uid && phone.effectiveAuthUser == uid && phone.password == secret)
        precondition(phone.domain == "push.connectedlink.net" && phone.port == 15061 && phone.transport == .tls)
        var invalidPBX = managed
        invalidPBX.domain = ManagedPairing.gatewayIPv4
        precondition(ManagedLogin(invalidPBX) == nil)
        precondition(!originalQR.contains(ManagedPairing.host))
        precondition(ManagedLogin(phone) == nil && phone.linkGoGateway == true && phone.enablePushWake)
        precondition(AccountQrCodec.encode(phone).isEmpty && AccountQrCodec.encode(reloaded.accounts[0]) == originalQR)
        precondition(AccountQrCodec.decode(originalQR)?.password == managed.password)
        precondition(AccountQrCodec.decode(originalQR)?.managedLine == nil)
        let nonce = String(repeating: "d", count: 32)
        precondition(phone.acceptsWake(line: uid, nonce: nonce))
        precondition(!phone.acceptsWake(line: nil, nonce: nonce) && !phone.acceptsWake(line: uid, nonce: nil))
        precondition(!phone.acceptsWake(line: uid, nonce: "bad"))
        var second = managed
        second.id = UUID()
        second.port = 46100
        second.managedLine = "lg" + String(repeating: "c", count: 24)
        second.managedSecret = String(repeating: "d", count: 48)
        let both = try store.save(second, in: stored)
        precondition(!both[1].connectionAccount.acceptsWake(line: uid, nonce: nonce))
        precondition(!phone.acceptsWake(line: second.managedLine, nonce: nonce))
        fake.passwords[managed.id] = fake.passwords[second.id]
        let swapped = try store.load()
        precondition(swapped.unavailable == [managed.id] && swapped.accounts[0].connectionAccount.password.isEmpty)
        second.managedSecret = "invalid"
        do { _ = try store.save(second, in: both); preconditionFailure("Accepted invalid secret") }
        catch CocoaError.coderInvalidValue {}
        fake.unavailable = second.id
        let locked = try store.load()
        precondition(locked.unavailable == [managed.id,second.id])
        precondition(locked.accounts.allSatisfy { $0.password.isEmpty && $0.managedSecret == nil })
        print("Managed activation, Keychain pairing, portable QR and per-line wake checks passed")
    }
}
