import Foundation

@main
struct DirectProvisioningChecks {
    static func main() {
        let blank = SipAccountConfig.newAccount()
        precondition(blank.port == 5060 && blank.transport == .udp)
        precondition(blank.id != SipAccountConfig.newAccount().id)
        precondition(blank.domain.isEmpty && blank.username.isEmpty && blank.password.isEmpty)
        let customPort = AccountQrCodec.decode("linkgo://sip?v=1&domain=192.0.2.15&user=123&port=35300")
        precondition(customPort?.port == 35300)
        let ns = SipProviderPreset.panasonicNS
        precondition(SipProviderPreset.allPresets.contains(ns))
        precondition(!ns.enablePushWake && !ns.useStun && ns.outboundProxy.isEmpty)
        precondition(ns.transport == .udp && ns.port == 5060)
        var account = SipAccountConfig(label: "Office", username: "361", authUsername: "ext361",
                                       password: "sample&+?#", domain: "192.0.2.1", port: ns.port,
                                       transport: ns.transport, registerIntervalSec: ns.registerIntervalSec,
                                       enablePushWake: ns.enablePushWake)
        for transport in SipTransportProtocol.allCases {
            account.transport = transport
            account.port = 55060
            let link = AccountQrCodec.encode(account)
            guard let decoded = AccountQrCodec.decode(link) else { preconditionFailure() }
            precondition(decoded.domain == account.domain && decoded.username == account.username)
            precondition(decoded.password == account.password && decoded.authUsername == account.authUsername)
            precondition(decoded.transport == transport && decoded.port == account.port)
            precondition(!decoded.enablePushWake && decoded.linkGoGateway != true)
            precondition(decoded.registerIntervalSec == ns.registerIntervalSec)
            let redacted = AccountQrCodec.encode(account, includePassword: false)
            precondition(AccountQrCodec.decode(redacted)?.password == "")
        }
        let legacy = AccountQrCodec.decode("linkgo://account?username=360&domain=pbx.invalid")
        precondition(legacy?.enablePushWake == true)
        precondition(legacy?.linkGoGateway != true)
        let gateway = "linkgo://account?username=359&domain=192.0.2.5&port=15062&gateway=1&push=1"
        precondition(AccountQrCodec.decode(gateway + "&password=unexpected") == nil)
        guard let imported = AccountQrCodec.decode(gateway + "&password=" + String(repeating: "a", count: 48))
            else { preconditionFailure() }
        precondition(imported.linkGoGateway == true && imported.enablePushWake)
        precondition(AccountQrCodec.decode(AccountQrCodec.encode(imported))?.linkGoGateway == true)
        print("NS preset, direct provisioning, credential exclusion and legacy links passed")
    }
}
