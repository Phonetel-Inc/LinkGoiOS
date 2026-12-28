import Foundation
import linphonesw

#if DEBUG
// Public certificate for the temporary 362 pilot. No private key is bundled.
enum MobilePilot {
    nonisolated static let host = "32.223.171.181"
    static let port = 15061
    static let certificate = """
-----BEGIN CERTIFICATE-----
MIIDUjCCAjqgAwIBAgIUDrdCzvbST0LVXz06gtsHaMpF66IwDQYJKoZIhvcNAQEL
BQAwGzEZMBcGA1UEAwwQTGlua0dvIDM2MiBwaWxvdDAeFw0yNjEyMjMyMTA5MzNa
Fw0yNzAxMDYyMTA5MzNaMBsxGTAXBgNVBAMMEExpbmtHbyAzNjIgcGlsb3QwggEi
MA0GCSqGSIb3DQEBAQUAA4IBDwAwggEKAoIBAQCz1wUcqwy0d559OzZOD+76npq8
XheLaFcetunjn/vnSS5qBXx0zbshpuickO5y2+WORjPgyklzA50vXTrOO3MewHlK
IjNHfmbF4hMpL2xcbTm5t16lgiRkDTo2o5+vokWayLYd0tbErvXia5oxZOQQ6R3s
ox7E07/pXjY4HTCDlLoOPPL7WNEYNb6N4khnPNGTPZKaw1Hrnyqh77TrzEQIjFIM
4mHE4rmYaT6rc+1K/LCeH1qzkV9Ex+QYF/U/8PHHDxjBbMi9keRICadBIH+xWjmm
RlEB7+K7vVoDekL+dMOj88H4QuncBuH7n6lcckXqWibPBrrZHtCqysa6i2t1AgMB
AAGjgY0wgYowHQYDVR0OBBYEFBq/lKz9BtZbcAST/lVYZfbhP4P6MB8GA1UdIwQY
MBaAFBq/lKz9BtZbcAST/lVYZfbhP4P6MBUGA1UdEQQOMAyHBMCoMgKHBCDfq7Uw
DAYDVR0TAQH/BAIwADAOBgNVHQ8BAf8EBAMCBaAwEwYDVR0lBAwwCgYIKwYBBQUH
AwEwDQYJKoZIhvcNAQELBQADggEBAGI+EWuXOahumO9RTr7isPdKoAk253vrYgcz
m1Yq0aBxcGyh9YouMmd7BFrO8wedWeOqYESsW4RIPynRgVecw1cHM29YxMY7ERYc
cQOx/9Qp+zbxBQFc9DnBmiZ3ryiCxj136l33s2CcA3xFk5aYzZhcOsk0INUNJYjG
ksIpdsOeIbVThb3gohgO9asMTHbgJHoROfzvyy0/oXEBgRyLr4RayrLTv1Bz1omF
whhWZezWLFOK8tq28v8wa7asUkZF38bfvUSXmIOcRA1q6480yFEIrenXuss1SzNb
OYGSmkuYIdU5mQuP/4eXXJsoWmqMXcHQcIqUiCMXG/jAPvBGq4c=
-----END CERTIFICATE-----

"""
    static func accepts(_ account: SipAccountConfig) -> Bool {
        account.managedLine == nil && account.username == "362" &&
            account.linkGoGateway == true && account.domain == host && account.port == port &&
            account.transport == .tls && account.outboundProxy.isEmpty
    }
}
#endif

protocol LinphoneSipBridgeDelegate: AnyObject {
    func didChangeSipReachability(_ reachable: Bool)
    func didChangeRegistrationState(
        accountLabel: String,
        sipAddress: String,
        transport: SipTransportProtocol,
        grantedSeconds: Int?,
        responseCode: Int,
        stateName: String,
        message: String
    )
    func didChangeTransferState(callId: String, state: Call.State)
    func didRejectSecondCall(remoteUri: String, displayName: String)
    func didReceiveIncomingCall(
        leg: UUID,
        callId: String,
        remoteUri: String,
        remoteDisplayName: String
    )
    func didChangeCallState(
        leg: UUID,
        callId: String,
        stateName: String,
        message: String,
        statusCode: Int,
        codecName: String,
        isIncoming: Bool
    )
    func didCaptureSipFrame(
        isOutgoing: Bool,
        rawMessage: String,
        summary: String,
        remoteHost: String,
        remotePort: Int
    )
    func didEmitBridgeLog(direction: SipLogDirection, summary: String, detail: String)
}

/// Wrapper around `linphonesw.Core` for LinkGo Voice on iOS.
/// Handles SIP registration (UDP/TCP/TLS), codecs, STUN/NAT, incoming & outgoing calls,
/// call transfer (REFER), mute, hold, DTMF, WAV call recording, RTP telemetry, and live SIP trace capture.
final class LinphoneSipBridge: CoreDelegate, LoggingServiceDelegate {
    static let shared = LinphoneSipBridge()

    weak var delegate: LinphoneSipBridgeDelegate?

    private var core: Core?
    private let calls = CallOwnership<Call>()
    private var accountObj: Account?
    private var currentAccountConfig: SipAccountConfig?
    private var activeRecordingPath: String?
    private var isRecordingStartedForCurrentCall = false
    // Linphone stores an unretained Swift wrapper pointer for callbacks on media threads.
    // Retain that exact wrapper for the lifetime of the shared bridge.
    private var loggingService: LoggingService?

    private var configuredKeepAlive: Int?
    private var secureGateway = false
    private var usingPilotTrust = false
    private init() {}

    private func setupCoreIfNeeded(keepAlive: Int = 25_000, gatewayTLS: Bool = false, pilotTrust: Bool = false) {
        if core != nil { return }

        if loggingService == nil {
            let logger = LoggingService.Instance
            loggingService = logger
            logger.domain = "LinkGoVoice"
            logger.logLevel = .Message
            logger.addDelegate(delegate: self)
        }

        let factory = Factory.Instance
        do {
            // These settings are read into Linphone's SIP stack during core startup.
            let config = try factory.createConfig(path: nil)
            config.setInt(section: "sip", key: "keepalive_period", value: keepAlive)
            config.setInt(section: "sip", key: "tcp_tls_keepalive", value: keepAlive > 0 ? 1 : 0)
            config.setInt(section: "sip", key: "auto_net_state_mon", value: 1)
            let newCore = try factory.createCoreWithConfig(config: config, systemContext: nil)
            // CallKitAndPushManager owns the app's single PKPushRegistry.
            newCore.pushNotificationEnabled = false
            newCore.addDelegate(delegate: self)
            newCore.callkitEnabled = true
            try newCore.start()
            if gatewayTLS {
                #if DEBUG
                if pilotTrust { newCore.rootCaData = MobilePilot.certificate }
                #endif
                newCore.verifyServerCertificates(yesno: true)
                newCore.verifyServerCn(yesno: true)
                try newCore.setMediaencryption(newValue: .SRTP)
                newCore.mediaEncryptionMandatory = true
            }
            secureGateway = gatewayTLS
            usingPilotTrust = pilotTrust
            newCore.keepAliveEnabled = keepAlive > 0
            configuredKeepAlive = keepAlive
            RegistrationHistory.record("Core started, keep-alive setting \(keepAlive) ms")
            self.core = newCore
        } catch {
            emitLog(.err, "Linphone startup failed: \(error)")
        }
    }

    private func emitLog(_ direction: SipLogDirection, _ summary: String, detail: String = "") {
        let bridgeDelegate = delegate
        DispatchQueue.main.async {
            bridgeDelegate?.didEmitBridgeLog(direction: direction, summary: summary, detail: detail)
        }
    }

    // MARK: - LoggingServiceDelegate (real SIP signaling capture for logs + PCAP)

    func onLogMessageWritten(logService: LoggingService, domain: String, level: LogLevel, message: String) {
        let isSent = message.contains("channel [") && message.contains("message sent to [")
        let isReceived = message.contains("channel [") && message.contains("received [") && (message.contains("new bytes from [") || message.contains("new bytes from:"))

        if isSent || isReceived {
            // Extract SIP start line for clean UI summary
            let lines = message.components(separatedBy: .newlines)
            if let summary = RegistrationPolicy.signal(lines, sent: isSent) {
                DispatchQueue.main.async { RegistrationHistory.record(summary) }
            }
            let sipLine = lines.first(where: { line in
                let t = line.trimmingCharacters(in: .whitespaces)
                return t.hasPrefix("SIP/2.0")
                    || t.hasPrefix("REGISTER ")
                    || t.hasPrefix("INVITE ")
                    || t.hasPrefix("ACK ")
                    || t.hasPrefix("BYE ")
                    || t.hasPrefix("CANCEL ")
                    || t.hasPrefix("OPTIONS ")
                    || t.hasPrefix("REFER ")
                    || t.hasPrefix("NOTIFY ")
                    || t.hasPrefix("UPDATE ")
                    || t.hasPrefix("PRACK ")
            })?.trimmingCharacters(in: .whitespaces)

            #if DEBUG
            // Only log numeric transaction data and header presence, never SIP headers.
            if let sequence = lines.first(where: { $0.lowercased().hasPrefix("cseq:") }) {
                let fields = sequence.split(whereSeparator: { $0.isWhitespace })
                if fields.count == 3, let number = UInt32(fields[1]),
                   fields[2] == "REFER" || fields[2] == "NOTIFY" {
                    let method = fields[2] == "REFER" ? "REFER" : "NOTIFY"
                    let direction = isSent ? "TX" : "RX"
                    let codes = lines.compactMap { line -> Int? in
                        let parts = line.split(separator: " ")
                        guard parts.count >= 2, parts[0] == "SIP/2.0" else { return nil }
                        return Int(parts[1])
                    }
                    print("[SIP] \(method) \(direction) cseq=\(number) status=\(codes)")
                }
                if fields.count == 3, fields[2] == "REGISTER", let number = UInt32(fields[1]) {
                    if isSent {
                        let authenticated = lines.contains {
                            $0.lowercased().hasPrefix("authorization:") || $0.lowercased().hasPrefix("proxy-authorization:")
                        }
                        print("[SIP] REGISTER TX cseq=\(number) auth=\(authenticated)")
                    } else if let line = sipLine, line.hasPrefix("SIP/2.0 "),
                              let code = line.split(separator: " ").dropFirst().first.flatMap({ Int($0) }) {
                        print("[SIP] REGISTER RX cseq=\(number) status=\(code)")
                    }
                }
            }
            #endif
            let remoteHost = currentAccountConfig?.targetHost ?? "0.0.0.0"
            let remotePort = currentAccountConfig?.port ?? 5060
            let summary = sipLine ?? (isSent ? "SIP TX" : "SIP RX")

            // Strip any Authorization / Proxy-Authorization credentials before UI display
            let sanitized = sanitizeSipMessage(message)
            let bridgeDelegate = delegate
            DispatchQueue.main.async {
                bridgeDelegate?.didCaptureSipFrame(
                    isOutgoing: isSent,
                    rawMessage: sanitized,
                    summary: summary,
                    remoteHost: remoteHost,
                    remotePort: remotePort
                )
            }
        } else if level == .Error || level == .Fatal {
            if message.contains("udp_listening_point"), message.contains("reopening server socket") {
                DispatchQueue.main.async { RegistrationHistory.record("UDP socket reopening") }
            }
            emitLog(.err, "Linphone [\(domain)]: \(message)")
        }
    }

    private func sanitizeSipMessage(_ raw: String) -> String {
        let lines = raw.components(separatedBy: .newlines)
        return lines.map { line in
            let lower = line.trimmingCharacters(in: .whitespaces).lowercased()
            if lower.hasPrefix("a=crypto:") || lower.hasPrefix("a=key-mgmt:") {
                return "a=<redacted>"
            }
            if lower.hasPrefix("authorization:") || lower.hasPrefix("proxy-authorization:") {
                return line.split(separator: ":", maxSplits: 1).first.map { "\($0): <redacted>" } ?? "<redacted>"
            }
            return line
        }.joined(separator: "\n")
    }

    // MARK: - CoreDelegate

    func onCallStateChanged(core: Core, call: Call, state: Call.State, message: String) {
        let incoming = state == .IncomingReceived || state == .PushIncomingReceived
        if incoming || state == .OutgoingInit {
            guard calls.claim(call) else {
                if incoming {
                    let address = call.remoteAddress
                    let uri = address?.asStringUriOnly() ?? "Unknown"
                    let name = address?.displayName ?? address?.username ?? "Unknown"
                    declineRingingCall(call)
                    delegate?.didRejectSecondCall(remoteUri: uri, displayName: name)
                }
                return
            }
        }
        // Ignore callbacks from busy, ended or superseded calls, including late Released.
        guard calls.current === call else { return }
        let leg = calls.token
        if state == .End || state == .Released || state == .Error {
            calls.release(call)
        }
        if let attempt = pendingTransfer, call === attempt.call {
            switch state {
            case .End, .Released, .Error:
                pendingTransfer = nil
            case .Paused where !attempt.sent:
                // Leave the re-INVITE callback before starting another transaction.
                DispatchQueue.main.async { self.sendRefer(attempt) }
            case .StreamsRunning where !attempt.sent:
                finishFailedTransfer(attempt)
            default: break
            }
        }
        let stateText = "\(state)"
        let callId = call.callLog?.callId ?? ""
        let statusCode = call.errorInfo?.protocolCode ?? 0
        let codecName = call.currentParams?.usedAudioPayloadType?.mimeType ?? ""
        let isIncoming = (call.dir == .Incoming)

        emitLog(.sys, "CallState: \(stateText) (\(statusCode)) — \(message)")

        if state == .IncomingReceived || state == .PushIncomingReceived {
            let remoteAddr = call.remoteAddress
            let remoteUri = remoteAddr?.asStringUriOnly() ?? remoteAddr?.asString() ?? "Unknown"
            let displayName = {
                if let dn = remoteAddr?.displayName?.trimmingCharacters(in: .whitespacesAndNewlines), !dn.isEmpty {
                    return dn
                }
                if let user = remoteAddr?.username?.trimmingCharacters(in: .whitespacesAndNewlines), !user.isEmpty {
                    return user
                }
                return remoteUri
            }()

            let bridgeDelegate = delegate
            DispatchQueue.main.async {
                bridgeDelegate?.didReceiveIncomingCall(
                    leg: leg,
                    callId: callId,
                    remoteUri: remoteUri,
                    remoteDisplayName: displayName
                )
            }
            return
        }

        if state == .StreamsRunning, let recPath = activeRecordingPath, !recPath.isEmpty, !isRecordingStartedForCurrentCall {
            call.startRecording()
            isRecordingStartedForCurrentCall = true
            emitLog(.sys, "Diagnostic WAV recording started")
        }

        if state == .End || state == .Released || state == .Error {
            if isRecordingStartedForCurrentCall {
                call.stopRecording()
                isRecordingStartedForCurrentCall = false
                emitLog(.sys, "Diagnostic WAV recording stopped")
            }
            activeRecordingPath = nil
        }

        let bridgeDelegate = delegate
        DispatchQueue.main.async {
            bridgeDelegate?.didChangeCallState(
                leg: leg,
                callId: callId,
                stateName: stateText,
                message: message,
                statusCode: statusCode,
                codecName: codecName,
                isIncoming: isIncoming
            )
        }
    }

    func onNetworkReachable(core: Core, reachable: Bool) {
        DispatchQueue.main.async { [weak self] in
            guard let self, self.core === core else { return }
            self.delegate?.didChangeSipReachability(reachable)
        }
    }

    var canRefresh: Bool { accountObj != nil && core?.isNetworkReachable == true }
    var registrationInProgress: Bool { accountObj?.state == .Progress || accountObj?.state == .Refreshing }

    func onAccountRegistrationStateChanged(core: Core, account: Account, state: RegistrationState, message: String) {
        guard account === accountObj else { return }
        #if DEBUG
        print("[SIP] Registration state=\(state) status=\(account.errorInfo?.protocolCode ?? 0)")
        #endif
        let stateText = "\(state)"
        emitLog(state == .Failed ? .err : .sys, "Registration: \(stateText) — \(message)")

        // Snapshot the result before a later SIP transaction can change the account.
        let responseCode = account.errorInfo?.protocolCode ?? 0
        let granted = state == .Ok ? RegistrationPolicy.grantedSeconds(
            contact: account.getCustomHeader(headerName: "Contact"),
            expires: account.getCustomHeader(headerName: "Expires")
        ) : nil
        let config = currentAccountConfig
        let bridgeDelegate = delegate
        DispatchQueue.main.async {
            guard let config, self.accountObj === account else { return }
            bridgeDelegate?.didChangeRegistrationState(
                accountLabel: config.label,
                sipAddress: config.sipAddress,
                transport: config.transport,
                grantedSeconds: granted,
                responseCode: responseCode,
                stateName: stateText,
                message: message
            )
        }
    }

    // MARK: - Registration & Configuration

    func configureAndRegister(
        account: SipAccountConfig,
        vendorSettings: VendorNetworkSettings,
        voipTokenHex: String
    ) {
        func fail(_ message: String) {
            emitLog(.err, message)
            delegate?.didChangeRegistrationState(
                accountLabel: account.label, sipAddress: account.sipAddress,
                transport: account.transport, grantedSeconds: nil,
                responseCode: -1, stateName: "Failed", message: message
            )
        }
        let interval = RegistrationPolicy.keepAliveMilliseconds(vendorSettings.keepAliveIntervalSec)
        #if DEBUG
        let pilotTrust = MobilePilot.accepts(account)
        #else
        let pilotTrust = false
        #endif
        let gatewayTLS = account.linkGoGateway == true && account.transport == .tls
        if let existing = core, configuredKeepAlive != interval || secureGateway != gatewayTLS || usingPilotTrust != pilotTrust {
            guard !hasActiveSipCall() else {
                fail("Apply connection changes after the call ends")
                return
            }
            existing.removeDelegate(delegate: self)
            accountObj = nil
            existing.stop()
            self.core = nil
        }
        setupCoreIfNeeded(keepAlive: interval, gatewayTLS: gatewayTLS, pilotTrust: pilotTrust)
        guard let core = self.core else {
            fail("Linphone Core not initialized")
            return
        }

        let factory = Factory.Instance

        // 1. Timeouts & keep-alive
        core.keepAliveEnabled = vendorSettings.keepAliveIntervalSec > 0
        core.sipTransportTimeout = max(2, vendorSettings.registerTimeoutSec) * 1000
        core.incTimeout = max(10, vendorSettings.callTimeoutSec)

        // 2. Audio Codec Preference (always keep telephone-event enabled for RFC 2833 DTMF)
        applyCodecPreference(account.codecPreference, on: core)

        // 3. STUN / NAT Policy
        let useStun = account.useStun || vendorSettings.stunEnabled
        let effectiveStun = !account.stunServer.trimmingCharacters(in: .whitespaces).isEmpty
            ? account.stunServer.trimmingCharacters(in: .whitespaces)
            : vendorSettings.stunServer.trimmingCharacters(in: .whitespaces)

        var configuredNatPolicy: NatPolicy?
        if let nat = try? core.createNatPolicy() {
            nat.stunEnabled = useStun && !effectiveStun.isEmpty
            nat.stunServer = (useStun && !effectiveStun.isEmpty) ? effectiveStun : nil
            nat.iceEnabled = false
            core.natPolicy = nat
            configuredNatPolicy = nat
        }

        // 4. Push notification VoIP token config
        if account.enablePushWake && !voipTokenHex.isEmpty, let pushConfig = core.pushNotificationConfig {
            pushConfig.provider = "apns"
            pushConfig.voipToken = voipTokenHex
            if let bundleId = Bundle.main.bundleIdentifier {
                pushConfig.bundleIdentifier = bundleId
            }
        }

        var step = "set SIP transports"
        do {
            // 5. SIP Transports
            if let transports = core.transports {
                let effectivePort = vendorSettings.localSipPort > 0 ? vendorSettings.localSipPort : -1
                switch account.transport {
                case .udp:
                    transports.udpPort = effectivePort
                    transports.tcpPort = 0
                    transports.tlsPort = 0
                case .tcp:
                    transports.udpPort = 0
                    transports.tcpPort = effectivePort
                    transports.tlsPort = 0
                case .tls:
                    transports.udpPort = 0
                    transports.tcpPort = 0
                    transports.tlsPort = effectivePort
                }
                try core.setTransports(newValue: transports)
            }

            // 6. Remove previous account if re-registering
            if let existing = accountObj {
                accountObj = nil
                core.removeAccount(account: existing)
            }

            // 7. Credentials
            core.clearAllAuthInfo()
            let authUser = account.effectiveAuthUser.trimmingCharacters(in: .whitespacesAndNewlines)
            let realmHost = account.domain.trimmingCharacters(in: .whitespacesAndNewlines)
            step = "create SIP credentials"
            let authInfo = try factory.createAuthInfo(
                username: account.username,
                userid: authUser == account.username ? nil : authUser,
                passwd: account.password,
                ha1: nil,
                realm: nil,
                domain: realmHost.isEmpty ? nil : realmHost
            )
            core.addAuthInfo(info: authInfo)

            // 8. Account Parameters
            let sipIdentityStr = "sip:\(account.sipAddress)"
            let transportLower = account.transport.rawValue.lowercased()
            let proxyHost = account.outboundProxy.trimmingCharacters(in: .whitespacesAndNewlines)
            let targetServerHost = proxyHost.isEmpty ? account.targetHost : proxyHost
            let serverUri = "sip:\(targetServerHost):\(account.port);transport=\(transportLower)"

            step = "create account parameters"
            let params = try core.createAccountParams()
            step = "parse SIP identity"
            let identity = try factory.createAddress(addr: sipIdentityStr)
            step = "parse SIP server address"
            let serverAddr = try factory.createAddress(addr: serverUri)

            step = "configure SIP account"
            try params.setIdentityaddress(newValue: identity)
            try params.setServeraddress(newValue: serverAddr)
            params.registerEnabled = true
            params.expires = max(30, account.registerIntervalSec)
            params.pushNotificationAllowed = account.enablePushWake && account.linkGoGateway != true
            if let nat = configuredNatPolicy {
                params.natPolicy = nat
            }
            if account.enablePushWake && !voipTokenHex.isEmpty, let pn = params.pushNotificationConfig {
                pn.provider = "apns"
                pn.voipToken = voipTokenHex
                if let bundleId = Bundle.main.bundleIdentifier {
                    pn.bundleIdentifier = bundleId
                }
            }


            let createdAccount = try core.createAccount(params: params)
            step = "add SIP account"
            currentAccountConfig = account
            accountObj = createdAccount
            do {
                try core.addAccount(account: createdAccount)
            } catch {
                accountObj = nil
                throw error
            }
            core.defaultAccount = createdAccount
        } catch {
            fail("Failed to \(step): \(error)")
            return
        }

        emitLog(
            .sys,
            "Configured \(account.sipAddress) via \(account.transport.rawValue):\(account.port)",
            detail: "codec=\(account.codecPreference.rawValue), stun=\(useStun ? effectiveStun : "off"), keepAlive=\(vendorSettings.keepAliveIntervalSec)s"
        )
    }

    func unregister() {
        guard let core = self.core, let existing = accountObj else { return }
        if let cloned = existing.params?.clone() {
            cloned.registerEnabled = false
            existing.params = cloned
        }
        core.removeAccount(account: existing)
        accountObj = nil
        emitLog(.sys, "Unregistered SIP account")
    }

    /// Refreshes SIP registration in place without tearing down active calls.
    func refreshRegistration(grantedSeconds: Int? = nil) {
        guard let accountObj, canRefresh, !registrationInProgress else { return }
        if let params = accountObj.params,
           let lifetime = RegistrationPolicy.renewalOverride(configured: params.expires, granted: grantedSeconds),
           let updated = params.clone() {
            // Changing expires schedules a REGISTER. Do not also call refreshRegister().
            updated.expires = lifetime
            accountObj.params = updated
            RegistrationHistory.record("Registration refresh using accepted lifetime \(lifetime)s")
            return
        }
        accountObj.refreshRegister()
        emitLog(.sys, "Triggered SIP REGISTER refresh")
    }

    func updateVoipPushToken(_ tokenHex: String) {
        guard let core = self.core, !tokenHex.isEmpty, currentAccountConfig?.enablePushWake == true,
              currentAccountConfig?.linkGoGateway != true,
              accountObj?.params?.pushNotificationConfig?.voipToken != tokenHex else { return }
        if let pn = core.pushNotificationConfig {
            pn.provider = "apns"
            pn.voipToken = tokenHex
            if let bundleId = Bundle.main.bundleIdentifier {
                pn.bundleIdentifier = bundleId
            }
        }
        if let account = accountObj, let cloned = account.params?.clone() {
            cloned.pushNotificationConfig?.provider = "apns"
            cloned.pushNotificationConfig?.voipToken = tokenHex
            // Assigning changed account parameters already triggers a REGISTER.
            account.params = cloned
        }
    }

    private func applyCodecPreference(_ preference: SipCodec, on core: Core) {
        for payload in core.audioPayloadTypes {
            let mime = payload.mimeType.uppercased()
            if mime == "TELEPHONE-EVENT" {
                _ = payload.enable(enabled: true)
                continue
            }
            switch preference {
            case .auto:
                let shouldEnable = (mime == "PCMU" || mime == "PCMA" || mime == "OPUS" || mime == "G722")
                _ = payload.enable(enabled: shouldEnable)
            case .pcmu:
                _ = payload.enable(enabled: mime == "PCMU")
            case .pcma:
                _ = payload.enable(enabled: mime == "PCMA")
            }
        }
    }

    // MARK: - Call Operations

    func hasActiveSipCall() -> Bool {
        guard let core = self.core else { return false }
        return core.currentCall != nil || !core.calls.isEmpty
    }

    func startCall(
        dialedTarget: String,
        domain: String,
        transport: SipTransportProtocol,
        port: Int,
        recordFilePath: String? = nil
    ) -> Bool {
        setupCoreIfNeeded()
        guard let core = self.core else {
            emitLog(.err, "Cannot start call: Linphone Core not initialized")
            return false
        }

        guard calls.current == nil else { return false }
        let sipUrl = dialedTarget.contains("@") ? "sip:\(dialedTarget)" : "sip:\(dialedTarget)@\(domain)"
        let address = core.interpretUrl(url: sipUrl, applyInternationalPrefix: false)
        let callParams = try? core.createCallParams(call: nil)

        guard let address = address, let callParams = callParams else {
            emitLog(.err, "Unable to prepare INVITE for \(sipUrl)")
            return false
        }

        callParams.mediaEncryption = (transport == .tls) ? .SRTP : .None
        if let recordFilePath = recordFilePath, !recordFilePath.isEmpty {
            callParams.recordFile = recordFilePath
            activeRecordingPath = recordFilePath
            isRecordingStartedForCurrentCall = false
        } else {
            activeRecordingPath = nil
            isRecordingStartedForCurrentCall = false
        }

        if let invitedCall = core.inviteAddressWithParams(addr: address, params: callParams) {
            // OutgoingInit may have fired synchronously inside inviteAddressWithParams.
            if invitedCall.state != .End && invitedCall.state != .Error && invitedCall.state != .Released {
                guard calls.claim(invitedCall) else { return false }
            }
            emitLog(.tx, "INVITE \(sipUrl) (port \(port), callId=\(invitedCall.callLog?.callId ?? "n/a"))")
            return true
        } else {
            emitLog(.err, "inviteAddressWithParams returned nil for \(sipUrl)")
            return false
        }
    }

    var currentLeg: UUID? { calls.current == nil ? nil : calls.token }

    private func ringingCall(for leg: UUID?) -> Call? {
        guard let leg, leg == calls.token, let call = calls.current,
              call.state == .IncomingReceived || call.state == .PushIncomingReceived || call.state == .IncomingEarlyMedia
        else { return nil }
        return call
    }

    func acceptIncomingCall(leg: UUID?, recordFilePath: String? = nil) -> Bool {
        guard let core, let call = ringingCall(for: leg) else {
            emitLog(.err, "No incoming SIP call available to accept")
            return false
        }

        do {
            if let recordFilePath = recordFilePath,
               !recordFilePath.isEmpty,
               let params = try? core.createCallParams(call: call) {
                params.recordFile = recordFilePath
                activeRecordingPath = recordFilePath
                isRecordingStartedForCurrentCall = false
                try call.acceptWithParams(params: params)
            } else {
                activeRecordingPath = nil
                isRecordingStartedForCurrentCall = false
                try call.accept()
            }
            emitLog(.tx, "Accepted incoming SIP call")
            return true
        } catch {
            emitLog(.err, "Failed to accept incoming call: \(error.localizedDescription)")
            return false
        }
    }

    func declineIncomingCall(leg: UUID?) {
        guard let call = ringingCall(for: leg) else { return }
        declineRingingCall(call)
    }

    private func declineRingingCall(_ call: Call) {
        do {
            // Let the PBX apply busy forwarding for this extension, including voicemail.
            try call.decline(reason: .Busy)
            emitLog(.tx, "Declined incoming call with 486 Busy Here")
        } catch {
            try? call.terminate()
            emitLog(.err, "Decline failed, terminated call: \(error.localizedDescription)")
        }
    }

    func hangupActiveCall(leg: UUID?) {
        if leg == calls.token, let call = calls.current {
            if isRecordingStartedForCurrentCall {
                call.stopRecording()
                isRecordingStartedForCurrentCall = false
            }
            try? call.terminate()
            emitLog(.tx, "BYE / Terminated active call")
        }
    }

    private final class TransferAttempt {
        let call: Call
        let destination: Address
        var resumeOnFailure: Bool
        var sent = false

        init(call: Call, destination: Address) {
            self.call = call
            self.destination = destination
            resumeOnFailure = call.state == .StreamsRunning || call.state == .Connected
        }
    }
    private var pendingTransfer: TransferAttempt?

    private func sendRefer(_ attempt: TransferAttempt) {
        guard pendingTransfer === attempt, !attempt.sent else { return }
        guard attempt.call.state == .Paused else {
            finishFailedTransfer(attempt)
            return
        }
        attempt.sent = true
        RegistrationHistory.record("Transfer state=hold confirmed, requesting REFER")
        do {
            try attempt.call.transferTo(referTo: attempt.destination)
        } catch {
            RegistrationHistory.record("Transfer state=local REFER failure")
            finishFailedTransfer(attempt)
        }
    }

    private func finishFailedTransfer(_ attempt: TransferAttempt, notify: Bool = true) {
        guard pendingTransfer === attempt else { return }
        pendingTransfer = nil
        if notify {
            delegate?.didChangeTransferState(callId: attempt.call.callLog?.callId ?? "", state: .Error)
        }
        guard attempt.resumeOnFailure else { return }
        DispatchQueue.main.async {
            guard self.pendingTransfer == nil, attempt.call.state == .Paused else { return }
            do {
                try attempt.call.resume()
                RegistrationHistory.record("Transfer state=resume requested")
            } catch {
                RegistrationHistory.record("Transfer state=manual resume needed")
            }
        }
    }

    func expireTransfer() {
        guard let attempt = pendingTransfer else { return }
        RegistrationHistory.record("Transfer state=timeout")
        finishFailedTransfer(attempt, notify: false)
    }

    func onTransferStateChanged(core: Core, transferred: Call, callState: Call.State) {
        guard let attempt = pendingTransfer, attempt.sent, transferred === attempt.call else { return }
        RegistrationHistory.record("Transfer state=\(callState)")
        emitLog(callState == .Error ? .err : .sys, "Transfer: \(callState)")
        if callState == .Error || callState == .End || callState == .Released {
            finishFailedTransfer(attempt)
            return
        }
        delegate?.didChangeTransferState(callId: transferred.callLog?.callId ?? "", state: callState)
        if callState == .Connected {
            pendingTransfer = nil
            if transferred.state != .End && transferred.state != .Released {
                do { try transferred.terminate() }
                catch { emitLog(.err, "Unable to release transferred call: \(error)") }
            }
        }
    }

    func transferCall(to referUri: String, callId: String) -> Bool {
        guard let call = calls.current, callId.isEmpty || call.callLog?.callId == callId else {
            RegistrationHistory.record("Transfer state=local failure (call lookup)")
            emitLog(.err, "Could not identify the call to transfer")
            return false
        }
        guard let referAddr = try? Factory.Instance.createAddress(addr: referUri) else {
            RegistrationHistory.record("Transfer state=local failure (address parsing)")
            emitLog(.err, "Invalid transfer target URI: \(referUri)")
            return false
        }
        guard pendingTransfer == nil else { return false }
        let attempt = TransferAttempt(call: call, destination: referAddr)
        pendingTransfer = attempt
        switch call.state {
        case .Paused:
            sendRefer(attempt)
        case .Pausing:
            break  // The user already initiated hold.
        case .Connected, .StreamsRunning:
            do {
                RegistrationHistory.record("Transfer state=requesting hold")
                try call.pause()
            } catch {
                pendingTransfer = nil
                RegistrationHistory.record("Transfer state=local hold failure")
                return false
            }
        default:
            pendingTransfer = nil
            RegistrationHistory.record("Transfer state=call unavailable")
            return false
        }
        return true
    }

    func setMicrophoneMuted(_ muted: Bool) {
        guard let core = self.core else { return }
        core.micEnabled = !muted
        emitLog(.sys, "Microphone \(muted ? "muted" : "unmuted")")
    }

    func setCallHeld(_ held: Bool) {
        guard let call = calls.current else { return }
        if let attempt = pendingTransfer, attempt.call === call {
            if held { attempt.resumeOnFailure = false }
            else { finishFailedTransfer(attempt) }
        }
        if held {
            try? call.pause()
        } else {
            try? call.resume()
        }
        emitLog(.sys, "Call \(held ? "placed on hold" : "resumed")")
    }

    func sendDtmfDigit(_ digit: String) {
        guard let call = calls.current,
              let scalar = digit.unicodeScalars.first,
              let utf8Byte = scalar.value <= 127 ? UInt8(scalar.value) : nil else { return }
        let cChar = CChar(bitPattern: utf8Byte)
        try? call.sendDtmf(dtmf: cChar)
        emitLog(.tx, "DTMF digit sent: \(digit)")
    }

    func setAudioSessionActive(_ active: Bool) {
        guard let core = self.core else { return }
        core.activateAudioSession(activated: active)
    }

    func setAudioRoute(_ route: AudioRoute) {
        guard let core = self.core else { return }
        let devices = core.audioDevices
        let target: AudioDevice?
        switch route {
        case .speaker:
            target = devices.first { $0.type == .Speaker }
        case .bluetooth:
            target = devices.first { $0.type == .Bluetooth || $0.type == .BluetoothA2DP }
        case .earpiece:
            target = devices.first { $0.type == .Earpiece }
        }
        if let device = target {
            calls.current?.outputAudioDevice = device
            core.outputAudioDevice = device
        }
    }

    func startRecordingActiveCall(to path: String) {
        guard let core = self.core, let call = calls.current else { return }
        if let params = try? core.createCallParams(call: call) {
            params.recordFile = path
            try? call.update(params: params)
        }
        activeRecordingPath = path
        call.startRecording()
        isRecordingStartedForCurrentCall = true
        emitLog(.sys, "Started mid-call WAV recording")
    }

    func stopRecordingActiveCall() {
        guard let call = calls.current, isRecordingStartedForCurrentCall else { return }
        call.stopRecording()
        isRecordingStartedForCurrentCall = false
        activeRecordingPath = nil
        emitLog(.sys, "Stopped mid-call WAV recording")
    }

    private func audioLevel(for call: Call) -> Double {
        // Linphone reports playback and microphone power in dBm0.
        return max(RtpTelemetry.meter(Double(call.playVolume)), RtpTelemetry.meter(Double(call.recordVolume)))
    }

    func currentAudioLevel() -> Double {
        guard let call = calls.current else { return 0 }
        return audioLevel(for: call)
    }

    func currentTelemetry() -> RtpTelemetry? {
        guard let call = calls.current else { return nil }
        guard let stats = call.audioStats else { return nil }
        let codec = call.currentParams?.usedAudioPayloadType?.mimeType ?? ""
        let rttMs = max(0, Int((stats.roundTripDelay * 1000.0).rounded()))
        let uploadKbps = Double(max(0, stats.uploadBandwidth))
        let downloadKbps = Double(max(0, stats.downloadBandwidth))
        return RtpTelemetry(
            packetsSent: stats.rtpPacketSent,
            packetsReceived: stats.rtpPacketRecv,
            packetsLost: stats.rtpCumPacketLoss,
            rttMs: rttMs,
            jitterMs: Double(max(0, stats.jitterBufferSizeMs)),
            uploadKbps: uploadKbps,
            downloadKbps: downloadKbps,
            codec: codec,
            micLevel: Int((100 * RtpTelemetry.meter(Double(call.recordVolume))).rounded()),
            playbackLevel: Int((100 * RtpTelemetry.meter(Double(call.playVolume))).rounded())
        )
    }
}
