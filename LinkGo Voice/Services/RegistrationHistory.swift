import Foundation

/// Extract numeric signaling facts only. Never persist a SIP header, URI or reason phrase.
enum RegistrationPolicy {
    static func keepAliveMilliseconds(_ seconds: Int) -> Int {
        seconds <= 0 ? 0 : min(120, max(10, seconds)) * 1_000
    }

    static func retryDelay(status: Int, attempt: Int) -> Int? {
        // Let Linphone handle challenges. Avoid credential lockouts and permanent failures.
        guard [0, 408, 500, 502, 503, 504].contains(status) else { return nil }
        return [8, 20, 45, 90, 180][min(4, max(0, attempt))]
    }

    // A binding's Contact expiry takes precedence over the general Expires header.
    // Do not guess which binding belongs to this phone in a contact list.
    static func grantedSeconds(contact: String, expires: String) -> Int? {
        guard !contact.contains(",") else { return nil }
        let parameters = contact.split(separator: ">", maxSplits: 1, omittingEmptySubsequences: false).last ?? ""
        for field in parameters.split(separator: ";", omittingEmptySubsequences: false).dropFirst() {
            let pair = field.split(separator: "=", maxSplits: 1)
            if pair.count == 2, pair[0].trimmingCharacters(in: .whitespaces).lowercased() == "expires" {
                return UInt32(pair[1].trimmingCharacters(in: .whitespaces)).map { Int($0) }
            }
        }
        return UInt32(expires.trimmingCharacters(in: .whitespaces)).map { Int($0) }
    }

    // Let Linphone negotiate the first REGISTER. Reuse a higher accepted lifetime
    // only on this live account, within the same range the editor allows.
    static func renewalOverride(configured: Int, granted: Int?) -> Int? {
        guard let granted, (30...3600).contains(granted), granted > configured else { return nil }
        return granted
    }

    static func canRefresh(isBusy: Bool, reachable: Bool, registering: Bool) -> Bool {
        !isBusy && reachable && !registering
    }

    static func signal(_ lines: [String], sent: Bool) -> String? {
        let headers = lines.map { $0.trimmingCharacters(in: .whitespaces) }
        guard let sequence = headers.first(where: { $0.lowercased().hasPrefix("cseq:") }) else { return nil }
        let fields = sequence.dropFirst(5).split(whereSeparator: { $0.isWhitespace })
        guard fields.count == 2, let number = UInt32(fields[0]) else { return nil }
        let method = fields[1].uppercased()
        guard ["REGISTER", "INVITE", "OPTIONS", "REFER", "NOTIFY"].contains(method) else { return nil }
        var summary = (sent ? "TX " : "RX ") + method + " #\(number)"
        for line in headers where line.hasPrefix("SIP/2.0 ") {
            if let status = Int(line.dropFirst(8).prefix(3)), (100...699).contains(status) {
                summary += " status=\(status)"
            }
        }
        if sent && method == "REFER" {
            let names = Set(headers.compactMap { line in
                line.firstIndex(of: ":").map { line[..<$0].lowercased() }
            })
            let authenticated = names.contains("authorization") || names.contains("proxy-authorization")
            let referredBy = names.contains("referred-by") || names.contains("b")
            summary += " auth=\(authenticated) referredBy=\(referredBy)"
        }
        if method == "REGISTER" {
            for line in headers {
                let value = line.lowercased()
                if value.hasPrefix("min-expires:"), let seconds = UInt32(value.dropFirst(12).trimmingCharacters(in: .whitespaces)) {
                    summary += " minimum=\(seconds)s"
                }
                if value.hasPrefix("expires:"), let seconds = UInt32(value.dropFirst(8).trimmingCharacters(in: .whitespaces)) {
                    summary += " expires=\(seconds)s"
                }
                if value.hasPrefix("contact:") || value.hasPrefix("m:") {
                    for part in value.components(separatedBy: ";expires=").dropFirst().prefix(4) {
                        if let seconds = UInt32(part.prefix(while: { $0.isNumber })) {
                            summary += " contact=\(seconds)s"
                        }
                    }
                }
            }
        }
        return summary
    }
}

enum RegistrationRoute: String {
    case offline, wifi = "Wi-Fi", cellular, ethernet = "Ethernet", other

    func isHandoff(from previous: Self?) -> Bool {
        previous != nil && previous != self && self != .offline
    }
}

/// Linphone owns normal renewal. Only intervene if it misses a deadline or the phone moves.
struct RegistrationLease {
    let confirmedAt: Date
    let granted: Int?
    let requested: Int

    var duration: Int { granted ?? requested }
    var isValid: Bool { duration > 0 }

    // The SDK can finish socket recovery just before the scene becomes active.
    func renewedDuringWake(backgroundSince: Date?, now: Date) -> Bool {
        guard let backgroundSince, confirmedAt >= backgroundSince else { return false }
        let age = now.timeIntervalSince(confirmedAt)
        return age >= 0 && age < 2 && !overdue(at: now)
    }

    func shouldRenewBeforeLock(at now: Date) -> Bool {
        now.timeIntervalSince(confirmedAt) >= min(30, Double(duration) / 2)
    }

    func overdue(at now: Date) -> Bool {
        now.timeIntervalSince(confirmedAt) >= Double(duration)
    }

    func summary(at now: Date) -> String {
        let age = max(0, Int(now.timeIntervalSince(confirmedAt)))
        let source = granted == nil ? "requested" : "granted"
        return "Last REGISTER OK \(age)s ago, \(source) \(duration)s" +
            (overdue(at: now) ? " (renewal overdue)" : "")
    }
}

@MainActor
enum RegistrationHistory {
    private static let key = "linkgo.registration.events.v1"
    static var entries: [String] { UserDefaults.standard.stringArray(forKey: key) ?? [] }

    static func record(_ event: String) {
        let line = Date().formatted(.iso8601) + " " + event
        UserDefaults.standard.set(Array(entries.suffix(249)) + [line], forKey: key)
        #if DEBUG
        print("[Standby] " + line)
        #endif
    }

    #if DEBUG
    // The debugger often disconnects before the first locked-screen renewal.
    // Replay only the existing redacted event history, never the raw SIP trace.
    static func printPreviousSessionEvents() {
        let previous = entries
        let start = previous.lastIndex { $0.contains(" Background, standby ") } ?? previous.startIndex
        let relevant = previous[start...].filter { event in
            [" Background,", " Foreground after ", " App launched", " Network path ", " SIP network ",
             " UDP socket ", " Standby check gap ", " Last standby check ", " Last REGISTER OK ", " REGISTER #",
             " Registration ", " refresh requested", " Manual unregister", " Incoming SIP call "]
                .contains { event.contains($0) }
        }
        for event in relevant.suffix(40) {
            print("[Previous standby] " + event)
        }
        for event in previous.filter({ $0.contains(" REFER #") || $0.contains(" NOTIFY #") || $0.contains(" Transfer state=") }).suffix(18) {
            print("[Previous transfer] " + event)
        }
    }
    #endif

    static func clear() { UserDefaults.standard.removeObject(forKey: key) }
}
