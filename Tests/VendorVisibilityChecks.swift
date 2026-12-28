import Foundation

@main
struct VendorVisibilityChecks {
    static func main() {
        var account = SipAccountConfig(
            label: "Reception", username: "361", password: "sample", domain: "pbx.example",
            outboundProxy: "proxy.example", port: 5091, transport: .tls, codecPreference: .pcma,
            stunServer: "nat.example", useStun: true, registerIntervalSec: 420,
            enablePushWake: false, linkGoGateway: false, isActive: true
        )
        precondition(account.displayName(vendor: false) == "Reception")
        precondition(account.displayDetails(vendor: false) == "Extension 361")
        precondition(account.displayDetails(vendor: true) == "361@pbx.example • TLS:5091")
        for label in [account.sipAddress, "SIP:361@pbx.example", "pbx.example", "proxy.example:5060"] {
            account.label = label
            precondition(account.displayName(vendor: false) == "Phone line")
            precondition(account.displayName(vendor: true) == label)
        }
        account.username = "sips:361@pbx.example;transport=tls"
        precondition(account.displayDetails(vendor: false) == "Extension 361")
        let failure = SipRegistrationState.error(accountLabel: "Reception", message: "SIP failure at pbx.example")
        precondition(failure.displayStatus(vendor: false) == "Registration failed")
        precondition(failure.displayStatus(vendor: true).contains("pbx.example"))

        // Simulate auto-lock with unsaved changes to every vendor-only field.
        var draft = account
        draft.outboundProxy = ""
        draft.transport = .udp
        draft.codecPreference = .pcmu
        draft.useStun = false
        draft.stunServer = ""
        draft.registerIntervalSec = 30
        draft.enablePushWake = true
        draft.linkGoGateway = true
        draft.label = "Sales"
        draft.username = "360"
        draft.authUsername = "a360"
        draft.password = "new"
        draft.domain = "other.example"
        draft.port = 5099
        let saved = draft.customerEdit(of: account)
        var expected = account
        expected.label = draft.label
        expected.username = draft.username
        expected.authUsername = draft.authUsername
        expected.password = draft.password
        expected.domain = draft.domain
        expected.port = draft.port
        precondition(saved == expected)
        let newLine = draft.customerEdit(of: nil)
        precondition(newLine.linkGoGateway == nil && newLine.registerIntervalSec == 300)
        precondition(newLine.outboundProxy.isEmpty && newLine.codecPreference == .auto)
        print("Vendor visibility, address masking and locked account edits passed")
    }
}
