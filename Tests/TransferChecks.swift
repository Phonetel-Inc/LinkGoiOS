import Foundation

@main
struct TransferChecks {
    static func main() {
        var settings = DialPlanSettings()
        func uri(_ target: String) -> String? {
            DialPlanProcessor.transferURI(target, domain: "pbx.example", settings: settings)
        }
        precondition(uri(" 362 ") == "sip:362@pbx.example")
        precondition(uri("sip:362@other.example:5090") == "sip:362@other.example:5090")
        precondition(uri("sips:362@other.example") == "sips:362@other.example")
        precondition(uri("name@other.example") == "sip:name@other.example")
        precondition(uri("303-555-1234") == "sip:93035551234@pbx.example")
        precondition(uri("914-555-0123") == "sip:99145550123@pbx.example")
        settings.mode = .usa11Digit
        settings.outboundPrefix = ""
        precondition(uri("303-555-1234") == "sip:13035551234@pbx.example")
        precondition(uri("  ") == nil)
        precondition(uri("362\r\nBad: header") == nil)
        settings.mode = .rawDirect
        settings.outboundPrefix = "9"
        precondition(uri("0362") == "sip:0362@pbx.example")
        print("Transfer URI checks passed")
    }
}
