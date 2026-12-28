import Foundation

@main
struct QRCompatibilityChecks {
    // Independent Android v1 fixtures. Use only fictional hosts and credentials.
    static let base = "linkgo://sip?v=1&domain=pbx.example&user=361&port=36060&transport=UDP"
    static let password = " +a&b=#?/%20é "
    static let canonical = base + "&pass=%20%2Ba%26b%3D%23%3F%2F%2520%C3%A9%20"
        + "&label=Caf%C3%A9%20%2B%20Sales&auth=agent%2B1&proxy=proxy.example"
        + "&codec=PCMA&useStun=1&stun=stun.example%3A3478&interval=313&push=0"

    static func decoded(_ text: String, line: UInt = #line) -> SipAccountConfig {
        guard let result = AccountQrCodec.decode(text) else {
            preconditionFailure("Valid QR rejected", line: line)
        }
        return result
    }

    static func main() {
        var office = SipAccountConfig(label: "Café + Sales", username: "361", authUsername: "agent+1",
                                      password: password, domain: "pbx.example", outboundProxy: "proxy.example",
                                      port: 36060, transport: .udp, codecPreference: .pcma,
                                      stunServer: "stun.example:3478", useStun: true,
                                      registerIntervalSec: 313, enablePushWake: false)
        precondition(AccountQrCodec.encode(office) == canonical)
        let scanned = decoded(canonical)
        office.id = scanned.id
        precondition(scanned == office && AccountQrCodec.canActivateOnScan(scanned))
        let omitted = AccountQrCodec.encode(office, includePassword: false)
        precondition(!omitted.contains("pass=") && !omitted.contains("%2520"))
        for text in [omitted, base, base + "&pass=", base + "&PASS", "sip:361@pbx.example",
                     #"{"domain":"pbx.example","user":"361","password":""}"#] {
            let account = decoded(text)
            precondition(account.password.isEmpty && !AccountQrCodec.canActivateOnScan(account))
        }
        var draft = decoded(omitted)
        draft.password = password
        let edited = draft.customerEdit(of: decoded(omitted))
        precondition(edited.password == password && edited.transport == .udp && edited.port == 36060)
        precondition(edited.useStun && edited.stunServer == office.stunServer && !edited.enablePushWake)
        precondition(edited.codecPreference == .pcma && edited.outboundProxy == "proxy.example")
        let gateway = decoded(base + "&gateway=1&pass=" + String(repeating: "b", count: 48))
        precondition(!AccountQrCodec.canActivateOnScan(gateway) && gateway.linkGoGateway == true)
        let gatewayDraft = decoded(AccountQrCodec.encode(gateway, includePassword: false))
        precondition(!AccountQrCodec.canActivateOnScan(gatewayDraft) && gatewayDraft.linkGoGateway == true)
        precondition(!AccountQrCodec.validGatewayPassword(gatewayDraft.password))

        // The QR always describes the PBX. Only the receiving iPhone chooses
        // managed setup, including when the Android QR has push turned off.
        let android = "linkgo://sip?v=1&domain=192.0.2.15&user=007&port=35300&transport=UDP"
            + "&pass=Only%2BTest%20%26%3D%23&label=Front%20Desk&push=0"
        var pbx = decoded(android)
        let withoutPassword = decoded(AccountQrCodec.encode(pbx, includePassword: false))
        precondition(ManagedLogin(withoutPassword) == nil && withoutPassword.password.isEmpty)
        precondition(ManagedLogin(pbx)?.password == "Only+Test &=#" && ManagedLogin(pbx)?.port == 35300)
        for scan in [true, false] {
            for input in [pbx, withoutPassword] {
                precondition(AccountQrCodec.route(input, managedByDefault: true, scannedInApp: scan) == .managed)
            }
            for input in [gateway, scanned, decoded("sips:361@192.0.2.12")] {
                precondition(AccountQrCodec.route(input, managedByDefault: true, scannedInApp: scan) == .directReview)
            }
        }
        precondition(AccountQrCodec.route(pbx, managedByDefault: false, scannedInApp: true) == .directActivation)
        precondition(AccountQrCodec.route(pbx, managedByDefault: false, scannedInApp: false) == .directReview)
        precondition(AccountQrCodec.route(withoutPassword, managedByDefault: false, scannedInApp: true) == .directReview)
        pbx.managedLine = "lg" + String(repeating: "f", count: 24)
        pbx.managedSecret = String(repeating: "a", count: 48)
        precondition(pbx.connectionAccount.domain == ManagedPairing.host && pbx.connectionAccount.enablePushWake)
        precondition(AccountQrCodec.encode(pbx) == android)
        precondition(AccountQrCodec.encode(pbx.connectionAccount).isEmpty)
        print("Managed QR import, password prompt, direct opt-out and portable Android export passed")

        for value in [" ", "  x  ", "+", "x+y z", "%2B", "&pass=other#?", "a=b;ü@", "тест 東京 🔑", "~!*/"] {
            office.password = value
            let link = AccountQrCodec.encode(office)
            precondition(!link.contains("+") && !link.contains(" ") && !link.contains("#"))
            precondition(decoded(link).password.utf8.elementsEqual(value.utf8))
        }
        for scheme in ["linkgo", "LINKGOVOICE", "phome", "voxline"] {
            let account = decoded(scheme + "://account?SeRVeR=pbx.example&USERNAME=361&PassWord=%20a+b%20&proto=SIPS")
            precondition(account.password == " a+b " && account.transport == .tls && account.port == 5061)
            precondition(account.label == "361@pbx.example" && account.enablePushWake)
            precondition(!account.useStun && account.stunServer == "stun.l.google.com:19302")
            precondition(account.registerIntervalSec == 300)
        }
        let aliases = decoded("linkgovoice://sip?SIP_SERVER=pbx.example&USER_ID=361&Pw=%20%2B%20"
            + "&AUTH_ID=auth&sip_proxy=proxy.example&ACCOUNT_NAME=West%20Office&protocol=tcp"
            + "&preferred_codec=G711_ULAW&STUN_ENABLED=yes&STUN_SERVER=stun.example&expiry=12&push_wake=no")
        precondition(aliases.username == "361" && aliases.password == " + " && aliases.authUsername == "auth")
        precondition(aliases.outboundProxy == "proxy.example" && aliases.label == "West Office")
        precondition(aliases.codecPreference == .pcmu && aliases.transport == .tcp && aliases.port == 5060)
        precondition(aliases.useStun && aliases.stunServer == "stun.example" && aliases.registerIntervalSec == 30)
        precondition(!aliases.enablePushWake)
        for key in ["MULAW", "G.711U", "PCMU", "G711_ULAW", "ULAW", "G711U"] {
            precondition(decoded(base + "&codec=" + key).codecPreference == .pcmu)
        }
        for key in ["ALAW", "G.711A", "PCMA", "G711_ALAW", "G711A"] {
            precondition(decoded(base + "&codec=" + key).codecPreference == .pcma)
        }

        let json = decoded("""
        {
          "sip_server": "pbx.example", "sip_user": "361", "auth_username": "auth",
          "secret": "  +%2B  ", "use_stun": true, "stun_server": "stun.example",
          "outbound_proxy": "proxy.example", "enable_push_wake": false,
          "register_interval_sec": 7200, "account_name": "West Office", "codec_preference": "G.711A"
        }
        """)
        precondition(json.password == "  +%2B  " && json.authUsername == "auth" && json.label == "West Office")
        precondition(json.useStun && json.stunServer == "stun.example" && !json.enablePushWake)
        precondition(json.outboundProxy == "proxy.example" && json.registerIntervalSec == 7200 && json.codecPreference == .pcma)
        let camel = decoded(#"{"host":"pbx.example","user":361,"password":" a+b ","authUsername":"agent","enablePushWake":true,"registerIntervalSec":313}"#)
        precondition(camel.password == " a+b " && camel.username == "361" && camel.authUsername == "agent")
        precondition(camel.registerIntervalSec == 313 && camel.enablePushWake)

        let sip = decoded("sip:%2B361:%20a+b%40%3A%3B%26%20@[2001:db8::1]:36060;transport=tcp?subject=sample")
        precondition(sip.username == "+361" && sip.password == " a+b@:;& ")
        precondition(sip.domain == "[2001:db8::1]" && sip.port == 36060 && sip.transport == .tcp)
        let sips = decoded("sips:361:pw@[::1];transport=tcp")
        precondition(sips.port == 5061 && sips.transport == .tls && sips.domain == "[::1]")
        for bad in [base + "&pass=%0D%0AInjected", base + "&label=%00", base + "&pass=a\tb",
                    base + "&auth=%C2%85", base + "&other=%0A", base + "&pass=%FF", base + "&pass=abc%",
                    base + "&port=65536", base + "&port=0", "linkgo://sip?host=x", "linkgo://sip?user=361",
                    "sips:361:x%0Ay@pbx.example", "sip:361@pbx.example:65536", "sip:361@[::1",
                    #"{"host":"pbx.example","user":"361","pass":"a\nb"}"#] {
            precondition(AccountQrCodec.decode(bad) == nil)
        }
        office.password = "bad\r\nvalue"
        precondition(AccountQrCodec.encode(office).isEmpty)
        print("LinkGo v1 encoding, Android and legacy aliases, scan activation, JSON, SIP, IPv6 and invalid inputs passed")
    }
}
