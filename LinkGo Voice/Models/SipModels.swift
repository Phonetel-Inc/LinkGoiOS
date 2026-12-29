import Foundation
import SwiftUI
import CommonCrypto

enum SipTransportProtocol: String, CaseIterable, Codable, Identifiable {
    case udp = "UDP"
    case tcp = "TCP"
    case tls = "TLS"

    var id: String { rawValue }

    var defaultPort: Int {
        switch self {
        case .udp, .tcp: return 5060
        case .tls: return 5061
        }
    }
}

enum SipCodec: String, CaseIterable, Codable, Identifiable {
    case auto = "AUTO"
    case pcmu = "PCMU"
    case pcma = "PCMA"

    var id: String { rawValue }

    var label: String {
        switch self {
        case .auto: return "Auto (PCMU/PCMA)"
        case .pcmu: return "G.711 μ-law (PCMU)"
        case .pcma: return "G.711 A-law (PCMA)"
        }
    }

    var payloadType: Int {
        switch self {
        case .auto, .pcmu: return 0
        case .pcma: return 8
        }
    }
}

struct SipProviderPreset: Identifiable, Hashable {
    let id: String
    let name: String
    let domain: String
    let port: Int
    let transport: SipTransportProtocol
    let outboundProxy: String
    let useStun: Bool
    let stunServer: String
    let registerIntervalSec: Int
    var enablePushWake = true

    static let panasonicNS = SipProviderPreset(
        id: "panasonic-ns",
        name: "Panasonic NS · Direct SIP",
        domain: "",
        port: 5060,
        transport: .udp,
        outboundProxy: "",
        useStun: false,
        stunServer: "",
        registerIntervalSec: 300,
        enablePushWake: false
    )

    static let allPresets: [SipProviderPreset] = [
        SipProviderPreset(
            id: "custom",
            name: "Custom / ConnectedLink",
            domain: "",
            port: 5060,
            transport: .udp,
            outboundProxy: "",
            useStun: false,
            stunServer: "stun.l.google.com:19302",
            registerIntervalSec: 300
        ),
        panasonicNS,
        SipProviderPreset(
            id: "voipms",
            name: "VoIP.ms",
            domain: "atlanta.voip.ms",
            port: 5060,
            transport: .udp,
            outboundProxy: "",
            useStun: true,
            stunServer: "stun.l.google.com:19302",
            registerIntervalSec: 300
        ),
        SipProviderPreset(
            id: "callcentric",
            name: "Callcentric",
            domain: "callcentric.com",
            port: 5060,
            transport: .udp,
            outboundProxy: "callcentric.com",
            useStun: true,
            stunServer: "stun.l.google.com:19302",
            registerIntervalSec: 300
        ),
        SipProviderPreset(
            id: "linphone",
            name: "Linphone.org",
            domain: "sip.linphone.org",
            port: 5061,
            transport: .tls,
            outboundProxy: "",
            useStun: false,
            stunServer: "stun.linphone.org:3478",
            registerIntervalSec: 600
        ),
        SipProviderPreset(
            id: "office",
            name: "Office PBX Server",
            domain: "pbx.company.local",
            port: 5060,
            transport: .udp,
            outboundProxy: "",
            useStun: false,
            stunServer: "stun.l.google.com:19302",
            registerIntervalSec: 120
        ),
        SipProviderPreset(
            id: "twilio",
            name: "Twilio SIP",
            domain: "example.sip.twilio.com",
            port: 5061,
            transport: .tls,
            outboundProxy: "",
            useStun: false,
            stunServer: "stun.l.google.com:19302",
            registerIntervalSec: 300
        )
    ]
}

struct ManagedPairing: Codable, Equatable {
    static let host = "push.connectedlink.net"
    static let gatewayIPv4 = "32.223.171.181"
    static let port = 15061
    #if DEBUG
    // Public SIP ID assigned to the original 362 sandbox pairing. Its password stays in Keychain.
    static let pilotID = "lg00000000000000000000362"
    static let environment = "sandbox"
    #else
    static let pilotID = ""  // The old sandbox account is never migrated in production.
    static let environment = "production"
    #endif

    let user: String
    let secret: String
    var valid: Bool {
        user.utf8.count == 26 && user.hasPrefix("lg") && secret.utf8.count == 48 &&
            (user.dropFirst(2) + secret).utf8.allSatisfy { (48...57).contains($0) || (97...102).contains($0) }
    }
}

struct ManagedLogin: Encodable {
    let host: String
    let port: Int
    let ext: String
    let auth: String
    let password: String
    let environment = ManagedPairing.environment
    enum CodingKeys: String, CodingKey {
        case host, port, ext = "extension", auth, password, environment
    }

    // Select the form independently of password presence. The PBX details in a
    // portable QR stay unchanged even when this iPhone uses push registration.
    static func supportsPBX(_ account: SipAccountConfig) -> Bool {
        let octets = account.domain.split(separator: ".", omittingEmptySubsequences: false)
        return account.linkGoGateway != true && account.transport == .udp && account.outboundProxy.isEmpty &&
            account.domain != ManagedPairing.gatewayIPv4 && octets.count == 4 &&
            octets.allSatisfy { text in UInt8(text).map { String($0) == text } ?? false } &&
            (1...65535).contains(account.port) && (1...32).contains(account.username.utf8.count) &&
            account.username.utf8.allSatisfy { (48...57).contains($0) } &&
            account.effectiveAuthUser.range(of: #"\A[A-Za-z0-9_.-]{1,64}\z"#, options: .regularExpression) != nil
    }

    init?(_ account: SipAccountConfig) {
        host = account.domain
        port = account.port
        ext = account.username
        auth = account.effectiveAuthUser
        password = account.password
        guard Self.supportsPBX(account),
              !password.hasPrefix(" "), !password.hasSuffix(" "),
              password.range(of: #"\A[A-Za-z0-9_.!@#$%+&= -]{1,128}\z"#, options: .regularExpression) != nil
        else { return nil }
    }
}

struct SipAccountConfig: Identifiable, Codable, Equatable {
    static func newAccount() -> Self {
        Self(label: "", username: "", password: "", domain: "")
    }

    var id: UUID = UUID()
    var label: String
    var username: String
    var authUsername: String = ""
    var password: String
    var domain: String
    var outboundProxy: String = ""
    var port: Int = 5060
    var transport: SipTransportProtocol = .udp
    var codecPreference: SipCodec = .auto
    var stunServer: String = "stun.l.google.com:19302"
    var useStun: Bool = false
    var registerIntervalSec: Int = 300
    var enablePushWake: Bool = true
    var linkGoGateway: Bool?
    var managedLine: String?
    var managedSecret: String?
    var isActive: Bool = false

    var isOriginalPilot: Bool {
        ManagedPairing.environment == "sandbox" && managedLine == nil && linkGoGateway == true &&
            username == "362" && domain == ManagedPairing.gatewayIPv4 && port == ManagedPairing.port &&
            transport == .tls && outboundProxy.isEmpty && password.utf8.count == 48 &&
            password.allSatisfy { $0.isHexDigit }
    }

    // Keep the original PBX login for editing and portable QR codes.
    var connectionAccount: Self {
        let upgrading = isOriginalPilot
        guard let line = managedLine ?? (upgrading ? ManagedPairing.pilotID : nil) else { return self }
        var result = self
        result.managedLine = line
        result.username = line
        result.authUsername = ""
        result.password = upgrading ? password : managedSecret ?? ""
        result.managedSecret = nil
        result.domain = ManagedPairing.host
        result.port = ManagedPairing.port
        result.transport = .tls
        result.outboundProxy = ""
        result.enablePushWake = true
        result.linkGoGateway = true
        result.useStun = false
        result.registerIntervalSec = 240
        return result
    }

    func acceptsWake(line: String?, nonce: String?) -> Bool {
        guard line == managedLine else { return false }
        guard let nonce else { return managedLine == nil }
        return linkGoGateway == true && enablePushWake &&
            nonce.utf8.count == 32 && nonce.allSatisfy { $0.isHexDigit }
    }

    // Imported lines may use the full SIP address as their saved label.
    func displayName(vendor: Bool) -> String {
        guard !vendor else { return label }
        let name = label.trimmingCharacters(in: .whitespacesAndNewlines)
        let hosts = [domain, outboundProxy].filter { !$0.isEmpty }
        if name.isEmpty || name.contains("@") || name.localizedCaseInsensitiveContains("sip:")
            || name.localizedCaseInsensitiveContains("sips:")
            || hosts.contains(where: { name.localizedCaseInsensitiveContains($0) }) {
            return "Phone line"
        }
        return name
    }

    var extensionNumber: String {
        var user = username.prefix { $0 != "@" && $0 != ";" }
        if user.lowercased().hasPrefix("sips:") { user = user.dropFirst(5) }
        else if user.lowercased().hasPrefix("sip:") { user = user.dropFirst(4) }
        return String(user.prefix { $0 != ":" })
    }

    func displayDetails(vendor: Bool) -> String {
        if vendor { return "\(sipAddress) • \(transport.rawValue):\(port)" }
        return "Extension \(extensionNumber)"
    }

    // Only apply the public form fields when a vendor session has expired.
    func customerEdit(of existing: Self?) -> Self {
        var saved = existing ?? Self(id: id, label: "", username: "", password: "", domain: "")
        saved.label = label
        saved.username = username
        saved.authUsername = authUsername
        saved.password = password
        saved.domain = domain
        saved.port = port
        return saved
    }

    var effectiveAuthUser: String {
        authUsername.trimmingCharacters(in: .whitespaces).isEmpty ? username : authUsername
    }

    var targetHost: String {
        outboundProxy.trimmingCharacters(in: .whitespaces).isEmpty ? domain : outboundProxy
    }

    var sipAddress: String {
        "\(username)@\(domain)"
    }
}

enum SipRegistrationState: Equatable {
    case noAccount
    case unregistered(accountLabel: String)
    case registering(accountLabel: String)
    case registered(accountLabel: String, sipAddress: String, expiresInSec: Int, transport: SipTransportProtocol, publicEndpoint: String?)
    case error(accountLabel: String, message: String)

    var statusText: String {
        switch self {
        case .noAccount: return "No Account"
        case .unregistered: return "Unregistered"
        case .registering: return "Registering..."
        case .registered: return "Registered"
        case .error(_, let msg): return "Error: \(msg)"
        }
    }

    func displayStatus(vendor: Bool) -> String {
        if !vendor, case .error = self { return "Registration failed" }
        return statusText
    }

    var isRegistered: Bool {
        if case .registered = self { return true }
        return false
    }

    var canRetry: Bool {
        switch self {
        case .unregistered, .error: return true
        default: return false
        }
    }
}

enum CallDirection: String, Codable {
    case outbound = "OUTBOUND"
    case inbound = "INBOUND"
    case missed = "MISSED"
}

enum CallOutcome: String, Codable {
    case connected = "CONNECTED"
    case noAnswer = "NO_ANSWER"
    case declined = "DECLINED"
    case failed = "FAILED"

    var shortLabel: String {
        switch self {
        case .connected: return "Connected"
        case .noAnswer: return "No answer"
        case .declined: return "Declined"
        case .failed: return "Failed"
        }
    }
}

enum SipCallState: String {
    case idle = "IDLE"
    case dialing = "DIALING"
    case ringing = "RINGING"
    case incoming = "INCOMING"
    case connected = "CONNECTED"
    case onHold = "ON_HOLD"
    case ending = "ENDING"
}

enum AudioRoute: String, CaseIterable, Identifiable {
    case earpiece = "Earpiece"
    case speaker = "Speaker"
    case bluetooth = "Bluetooth"

    var id: String { rawValue }
}

enum CellularCallPolicy: String, CaseIterable, Codable, Identifiable {
    case holdAndResume = "HOLD_AND_RESUME"
    case keepActive = "KEEP_ACTIVE"
    case endLinkGoCall = "END_LINKGO_CALL"

    var id: String { rawValue }

    var label: String {
        switch self {
        case .holdAndResume: return "Hold & Auto-Resume"
        case .keepActive: return "Keep LinkGo Active"
        case .endLinkGoCall: return "End LinkGo Call"
        }
    }

    var description: String {
        switch self {
        case .holdAndResume:
            return "Places your LinkGo call on hold if you answer a regular cellular call, and automatically resumes it when the cellular call ends."
        case .keepActive:
            return "Keeps your LinkGo call active if you decline a cellular call and restores call audio routing immediately."
        case .endLinkGoCall:
            return "Automatically ends your LinkGo call if you answer an incoming cellular call."
        }
    }
}

enum AppThemeMode: String, CaseIterable, Codable, Identifiable {
    case system = "System"
    case light = "Light"
    case dark = "Dark"

    var id: String { rawValue }

    var colorScheme: ColorScheme? {
        switch self {
        case .system: return nil
        case .light: return .light
        case .dark: return .dark
        }
    }
}

struct VendorNetworkSettings: Codable, Equatable {
    var localSipPort: Int = 5076
    var registerTimeoutSec: Int = 5
    var callTimeoutSec: Int = 45
    var keepAliveIntervalSec: Int = 25
    var stunEnabled: Bool = false
    var stunServer: String = "stun.l.google.com:19302"

    // Local UI preference only. Gateway authorization is independent of this check.
    static func verifyVendorCode(_ input: String, bundle: Bundle = .main) -> Bool {
        let code = input.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !code.isEmpty, code.utf8.count <= 256,
              let url = bundle.url(forResource: "VendorAccess", withExtension: "plist"),
              let data = try? Data(contentsOf: url),
              let config = try? PropertyListDecoder().decode([String: Data].self, from: data),
              let salt = config["salt"], salt.count == 16,
              let verifier = config["verifier"], verifier.count == 32 else { return false }
        var result = [UInt8](repeating: 0, count: 32)
        let status = code.withCString { password in
            salt.withUnsafeBytes { bytes in
                CCKeyDerivationPBKDF(CCPBKDFAlgorithm(kCCPBKDF2), password, code.utf8.count,
                                     bytes.bindMemory(to: UInt8.self).baseAddress, salt.count,
                                     CCPseudoRandomAlgorithm(kCCPRFHmacAlgSHA256), 600_000, &result, 32)
            }
        }
        return status == kCCSuccess && Data(result) == verifier
    }
}

enum SipLogDirection: String, Codable {
    case tx = "TX"
    case rx = "RX"
    case sys = "SYS"
    case err = "ERR"
}

struct SipLogEntry: Identifiable, Codable, Equatable {
    var id: UUID = UUID()
    var timestamp: Date = Date()
    var direction: SipLogDirection
    var summary: String
    var detail: String = ""

    var formattedLine: String {
        let formatter = DateFormatter()
        formatter.dateFormat = "HH:mm:ss.SSS"
        let ts = formatter.string(from: timestamp)
        if detail.isEmpty {
            return "[\(ts)] [\(direction.rawValue)] \(summary)"
        }
        return "[\(ts)] [\(direction.rawValue)] \(summary)\n\(detail)"
    }
}

struct StunResult: Equatable {
    let publicIp: String
    let publicPort: Int
    let stunServer: String
    let latencyMs: Int

    var endpointString: String {
        "\(publicIp):\(publicPort)"
    }
}

struct RtpTelemetry: Equatable {
    var packetsSent: UInt64 = 0
    var packetsReceived: UInt64 = 0
    var packetsLost: Int64 = 0
    var rttMs: Int = 0
    var jitterMs: Double = 0
    var uploadKbps: Double = 0
    var downloadKbps: Double = 0
    var codec: String = ""
    var micLevel: Int = 0
    var playbackLevel: Int = 0

    static func meter(_ power: Double) -> Double {
        guard power.isFinite else { return 0 }
        return min(1, max(0, (power + 55) / 50))
    }
}

/// Aggregate meter readings and counters only. Never store audio or accessory names.
struct CallMediaSummary {
    private(set) var samples = 0
    private(set) var peakMic = 0
    private(set) var peakPlayback = 0
    private(set) var output: Output = .unknown
    enum Output: String { case receiver, speaker, bluetooth, headphones, external, unknown }

    mutating func sample(_ stats: RtpTelemetry, output: Output) {
        samples += 1
        peakMic = max(peakMic, stats.micLevel)
        peakPlayback = max(peakPlayback, stats.playbackLevel)
        self.output = output
    }

    func report(_ stats: RtpTelemetry) -> String? {
        guard samples > 0 else { return nil }
        return "Media TX=\(stats.packetsSent) RX=\(stats.packetsReceived) lost=\(stats.packetsLost)" +
            " peakMic=\(peakMic) peakPlayback=\(peakPlayback) output=\(output.rawValue) samples=\(samples)"
    }
}

struct RecentCallItem: Identifiable, Codable, Equatable {
    var id: UUID = UUID()
    var remoteNumber: String
    var displayName: String
    var direction: CallDirection
    var outcome: CallOutcome
    var timestamp: Date = Date()
    var durationSec: Int = 0
    var codecUsed: String = ""

    enum CodingKeys: String, CodingKey {
        case id, remoteNumber, displayName, direction, outcome, timestamp, durationSec, codecUsed
    }

    init(
        id: UUID = UUID(),
        remoteNumber: String,
        displayName: String,
        direction: CallDirection,
        outcome: CallOutcome,
        timestamp: Date = Date(),
        durationSec: Int = 0,
        codecUsed: String = ""
    ) {
        self.id = id
        self.remoteNumber = remoteNumber
        self.displayName = displayName
        self.direction = direction
        self.outcome = outcome
        self.timestamp = timestamp
        self.durationSec = durationSec
        self.codecUsed = codecUsed
    }

    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        id = try c.decodeIfPresent(UUID.self, forKey: .id) ?? UUID()
        remoteNumber = try c.decode(String.self, forKey: .remoteNumber)
        displayName = try c.decode(String.self, forKey: .displayName)
        direction = try c.decode(CallDirection.self, forKey: .direction)
        outcome = try c.decode(CallOutcome.self, forKey: .outcome)
        timestamp = try c.decodeIfPresent(Date.self, forKey: .timestamp) ?? Date()
        durationSec = try c.decodeIfPresent(Int.self, forKey: .durationSec) ?? 0
        codecUsed = try c.decodeIfPresent(String.self, forKey: .codecUsed) ?? ""
    }
}

struct LinkGoContact: Identifiable, Codable, Equatable {
    var id: UUID = UUID()
    var name: String
    var number: String
    var note: String = ""
    var isFavorite: Bool = false
    var deviceContactKey: String? = nil
    var createdAt: Date = Date()

    enum CodingKeys: String, CodingKey {
        case id, name, number, note, isFavorite, deviceContactKey, createdAt
    }

    init(
        id: UUID = UUID(),
        name: String,
        number: String,
        note: String = "",
        isFavorite: Bool = false,
        deviceContactKey: String? = nil,
        createdAt: Date = Date()
    ) {
        self.id = id
        self.name = name
        self.number = number
        self.note = note
        self.isFavorite = isFavorite
        self.deviceContactKey = deviceContactKey
        self.createdAt = createdAt
    }

    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        id = try c.decodeIfPresent(UUID.self, forKey: .id) ?? UUID()
        name = try c.decode(String.self, forKey: .name)
        number = try c.decode(String.self, forKey: .number)
        note = try c.decodeIfPresent(String.self, forKey: .note) ?? ""
        isFavorite = try c.decodeIfPresent(Bool.self, forKey: .isFavorite) ?? false
        deviceContactKey = try c.decodeIfPresent(String.self, forKey: .deviceContactKey)
        createdAt = try c.decodeIfPresent(Date.self, forKey: .createdAt) ?? Date()
    }
}

struct ActiveCallSession: Identifiable {
    let id: UUID
    var sipLeg: UUID? = nil
    var callId: String = ""
    let remoteUri: String
    let remoteDisplayName: String
    let direction: CallDirection
    var state: SipCallState
    let startTime: Date
    var connectedTime: Date?
    var isMuted: Bool = false
    var isOnHold: Bool = false
    var isPausedForCellular: Bool = false
    var isTransferring: Bool = false
    var audioRoute: AudioRoute = .earpiece
    var dtmfDigitsSent: String = ""
    var codecName: String = ""
    var statusDetail: String = ""
    var telemetry: RtpTelemetry = RtpTelemetry()
    var mediaSummary = CallMediaSummary()

    /// Use only the final result after any dial-plan retry. A PBX reason phrase
    /// can contain a SIP address, so leave the raw response in diagnostics.
    func outgoingFailureMessage(status: Int, isError: Bool) -> String? {
        guard direction == .outbound, connectedTime == nil, status != 487,
              isError || (400...699).contains(status) else { return nil }
        switch status {
        case 480: return "Temporarily unavailable"
        case 486, 600: return "Line busy"
        case 603: return "Call declined"
        case 403: return "Call not permitted"
        case 404, 604: return "Number not found"
        case 484: return "Incomplete number"
        case 408, 504: return "Call timed out"
        case 502, 503: return "Phone service unavailable"
        default: return "Call failed"
        }
    }
}
