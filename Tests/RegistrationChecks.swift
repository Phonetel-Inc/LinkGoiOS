import Foundation

@main
struct RegistrationChecks {
    @MainActor static func main() {
        typealias Policy = RegistrationPolicy
        precondition(Policy.keepAliveMilliseconds(25) == 25_000)
        precondition(Policy.keepAliveMilliseconds(0) == 0)
        precondition(Policy.keepAliveMilliseconds(Int.max) == 120_000)
        for code in [401, 403, 404, 407, 423, 488] {
            precondition(Policy.retryDelay(status: code, attempt: 0) == nil)
        }
        for code in [0, 408, 500, 502, 503, 504] {
            precondition(Policy.retryDelay(status: code, attempt: 0) == 8)
            precondition(Policy.retryDelay(status: code, attempt: 30) == 180)
        }
        precondition(Policy.grantedSeconds(contact: "<sip:361@pbx>;expires=120", expires: "300") == 120)
        precondition(Policy.grantedSeconds(contact: "sip:361@pbx; ExPiReS = 60", expires: "") == 60)
        precondition(Policy.grantedSeconds(contact: "<sip:361@pbx;expires=10>", expires: " 300 ") == 300)
        precondition(Policy.grantedSeconds(contact: "", expires: "") == nil)
        precondition(Policy.grantedSeconds(contact: "<sip:361@a>;expires=30, <sip:361@b>;expires=90", expires: "") == nil)
        precondition(Policy.grantedSeconds(contact: "<sip:361@pbx>;expires=0", expires: "300") == 0)
        precondition(Policy.grantedSeconds(contact: "", expires: "-1") == nil)
        let start = Date(timeIntervalSince1970: 100)
        precondition(!RegistrationLease(confirmedAt: start, granted: 0, requested: 300).isValid)
        precondition(!RegistrationRoute.wifi.isHandoff(from: nil))
        precondition(!RegistrationRoute.wifi.isHandoff(from: .wifi))
        precondition(!RegistrationRoute.offline.isHandoff(from: .cellular))
        precondition(RegistrationRoute.wifi.isHandoff(from: .offline))
        precondition(RegistrationRoute.cellular.isHandoff(from: .wifi))
        precondition(RegistrationRoute.wifi.isHandoff(from: .cellular))
        precondition(!Policy.canRefresh(isBusy: true, reachable: true, registering: false))
        precondition(!Policy.canRefresh(isBusy: false, reachable: false, registering: false))
        precondition(!Policy.canRefresh(isBusy: false, reachable: true, registering: true))
        precondition(Policy.canRefresh(isBusy: false, reachable: true, registering: false))
        let rejection = ["SIP/2.0 423 Interval Too Brief", "CSeq: 29 REGISTER", "Min-Expires: 313"]
        precondition(Policy.signal(rejection, sent: false) == "RX REGISTER #29 status=423 minimum=313s")
        precondition(Policy.renewalOverride(configured: 312, granted: 313) == 313)
        for grant in [nil, 0, 290, 312, 3601] as [Int?] {
            precondition(Policy.renewalOverride(configured: 312, granted: grant) == nil)
        }
        let recovered = RegistrationLease(confirmedAt: start, granted: 313, requested: 312)
        let locked = start.addingTimeInterval(-1438)
        precondition(recovered.renewedDuringWake(backgroundSince: locked, now: start.addingTimeInterval(0.188)))
        precondition(!recovered.renewedDuringWake(backgroundSince: nil, now: start))
        precondition(!recovered.renewedDuringWake(backgroundSince: start.addingTimeInterval(0.1), now: start.addingTimeInterval(1)))
        precondition(!recovered.renewedDuringWake(backgroundSince: locked, now: start.addingTimeInterval(3)))
        precondition(recovered.overdue(at: start.addingTimeInterval(1438)))
        let short = RegistrationLease(confirmedAt: start, granted: 30, requested: 300)
        precondition(!short.shouldRenewBeforeLock(at: start.addingTimeInterval(14)))
        precondition(short.shouldRenewBeforeLock(at: start.addingTimeInterval(15)))
        precondition(!short.overdue(at: start.addingTimeInterval(29)))
        precondition(short.overdue(at: start.addingTimeInterval(30)))
        precondition(short.summary(at: start.addingTimeInterval(90)).contains("granted 30s (renewal overdue)"))
        let unknown = RegistrationLease(confirmedAt: start, granted: nil, requested: 300)
        precondition(!unknown.overdue(at: start.addingTimeInterval(299)))
        precondition(unknown.summary(at: start).contains("requested 300s"))
        let sent = ["REGISTER sip:private.invalid SIP/2.0", "CSeq: 19 REGISTER",
                    "Authorization: test-secret", "Expires: 0", "Contact: <sip:secret@private.invalid>;expires=0"]
        precondition(Policy.signal(sent, sent: true) == "TX REGISTER #19 expires=0s contact=0s")
        let received = ["SIP/2.0 200 OK", "CSeq: 25 REGISTER", "Contact: <sip:test@pbx>;expires=240"]
        precondition(Policy.signal(received, sent: false) == "RX REGISTER #25 status=200 contact=240s")
        precondition(Policy.signal(["CSeq: 9 INVITE", "SIP/2.0 480 Unavailable"], sent: false) == "RX INVITE #9 status=480")
        precondition(Policy.signal(["CSeq: 3 Secret"], sent: true) == nil)
        precondition(Policy.signal(["CSeq: invalid REGISTER"], sent: true) == nil)
        precondition(Policy.signal(["CSeq: 17 NOTIFY", "SIP/2.0 486 Busy Here"], sent: false) == "RX NOTIFY #17 status=486")
        let refer = ["CSeq: 41 REFER", "Proxy-Authorization: private", "Referred-By: <sip:private@example.invalid>"]
        precondition(Policy.signal(refer, sent: true) == "TX REFER #41 auth=true referredBy=true")
        precondition(Policy.signal(["CSeq: 41 REFER", "SIP/2.0 407 Proxy Authentication Required"], sent: false)
                     == "RX REFER #41 status=407")
        print("Registration checks passed")
    }
}
