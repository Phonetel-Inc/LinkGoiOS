import Foundation

enum CallHandlingMode: String, CaseIterable, Codable, Identifiable {
    case acceptCalls = "ACCEPT_CALLS"
    case appDnd = "APP_DND"
    case sendToVoicemail = "SEND_TO_VOICEMAIL"

    var id: String { rawValue }

    var label: String {
        switch self {
        case .acceptCalls: return "Accept Calls"
        case .appDnd: return "Do Not Disturb (App Only)"
        case .sendToVoicemail: return "Send to Voicemail"
        }
    }

    var shortLabel: String {
        switch self {
        case .acceptCalls: return "Available"
        case .appDnd: return "DND"
        case .sendToVoicemail: return "Voicemail"
        }
    }
}

enum TimedAvailabilityMode: String, CaseIterable, Codable, Identifiable {
    case appDnd = "APP_DND"
    case sendToVoicemail = "SEND_TO_VOICEMAIL"

    var id: String { rawValue }

    var label: String {
        switch self {
        case .appDnd: return "Do Not Disturb (App Only)"
        case .sendToVoicemail: return "Send to Voicemail"
        }
    }

    var handlingMode: CallHandlingMode {
        switch self {
        case .appDnd: return .appDnd
        case .sendToVoicemail: return .sendToVoicemail
        }
    }
}

enum ScheduleAction: String, CaseIterable, Codable, Identifiable {
    case acceptCalls = "ACCEPT_CALLS"
    case appDnd = "APP_DND"
    case sendToVoicemail = "SEND_TO_VOICEMAIL"

    var id: String { rawValue }

    var label: String {
        switch self {
        case .acceptCalls: return "Receive Calls"
        case .appDnd: return "App Do Not Disturb"
        case .sendToVoicemail: return "Send to Voicemail"
        }
    }

    var handlingMode: CallHandlingMode {
        switch self {
        case .acceptCalls: return .acceptCalls
        case .appDnd: return .appDnd
        case .sendToVoicemail: return .sendToVoicemail
        }
    }
}

enum ScheduleRecurrence: String, CaseIterable, Codable, Identifiable {
    case weekly = "WEEKLY"
    case biweekly = "BIWEEKLY"
    case specificDate = "SPECIFIC_DATE"

    var id: String { rawValue }

    var label: String {
        switch self {
        case .weekly: return "Weekly"
        case .biweekly: return "Every 2 Weeks"
        case .specificDate: return "Specific Date"
        }
    }
}

struct CallScheduleRule: Identifiable, Codable, Equatable {
    var id: UUID = UUID()
    var name: String
    var enabled: Bool = true
    var action: ScheduleAction = .acceptCalls
    var recurrence: ScheduleRecurrence = .weekly
    /// ISO weekday values: 1 = Monday ... 7 = Sunday
    var daysOfWeek: [Int] = [1, 2, 3, 4, 5]
    /// Minutes since midnight (0...1439)
    var startMinutes: Int = 9 * 60
    /// Minutes since midnight (0...1439). If endMinutes <= startMinutes, wraps overnight into next day.
    var endMinutes: Int = 17 * 60
    /// Anchor date (yyyy-MM-dd) for biweekly parity
    var anchorDateIso: String? = nil
    /// Exact date (yyyy-MM-dd) for specificDate recurrence
    var specificDateIso: String? = nil
}

struct CallAvailabilitySettings: Codable, Equatable {
    var manualDndEnabled: Bool = false
    var manualSendToVoicemailEnabled: Bool = false
    var timedMode: TimedAvailabilityMode? = nil
    var timedUntilEpochMs: Int64? = nil
    var offScheduleMode: CallHandlingMode = .appDnd
    var schedules: [CallScheduleRule] = []
}

struct CallAvailabilityStatus: Equatable {
    let effectiveMode: CallHandlingMode
    let headline: String
    let detail: String
    let activeRuleName: String?
    let isManualOverride: Bool
    let isTimedOverride: Bool
    let timedRemainingMinutes: Int?
    let hasActiveSchedules: Bool

    static let available = CallAvailabilityStatus(
        effectiveMode: .acceptCalls,
        headline: "Available for Calls",
        detail: "Incoming SIP calls will ring LinkGo Voice.",
        activeRuleName: nil,
        isManualOverride: false,
        isTimedOverride: false,
        timedRemainingMinutes: nil,
        hasActiveSchedules: false
    )
}

enum CallAvailabilityEvaluator {
    private static let isoFormatter: DateFormatter = {
        let df = DateFormatter()
        df.calendar = Calendar(identifier: .gregorian)
        df.locale = Locale(identifier: "en_US_POSIX")
        df.dateFormat = "yyyy-MM-dd"
        return df
    }()

    private static let timeFormatter: DateFormatter = {
        let df = DateFormatter()
        df.dateStyle = .none
        df.timeStyle = .short
        return df
    }()

    static func isoDateString(from date: Date) -> String {
        isoFormatter.string(from: date)
    }

    static func parseIsoDate(_ value: String?) -> Date? {
        guard let value = value?.trimmingCharacters(in: .whitespacesAndNewlines), !value.isEmpty else {
            return nil
        }
        return isoFormatter.date(from: value)
    }

    static func evaluate(settings: CallAvailabilitySettings, now: Date = Date()) -> CallAvailabilityStatus {
        let enabledSchedules = settings.schedules.filter(\.enabled)
        let hasActiveSchedules = !enabledSchedules.isEmpty

        // 1. Manual Send to Voicemail has highest precedence (affects whole extension)
        if settings.manualSendToVoicemailEnabled {
            return CallAvailabilityStatus(
                effectiveMode: .sendToVoicemail,
                headline: "Sending Calls to Voicemail",
                detail: "Manual override: incoming calls are rejected with 486 Busy Here so PBX routes straight to voicemail.",
                activeRuleName: nil,
                isManualOverride: true,
                isTimedOverride: false,
                timedRemainingMinutes: nil,
                hasActiveSchedules: hasActiveSchedules
            )
        }

        // 2. Manual App-Only DND
        if settings.manualDndEnabled {
            return CallAvailabilityStatus(
                effectiveMode: .appDnd,
                headline: "Do Not Disturb (App Only)",
                detail: "LinkGo Voice stays silent while your desk phone or other devices continue ringing normally.",
                activeRuleName: nil,
                isManualOverride: true,
                isTimedOverride: false,
                timedRemainingMinutes: nil,
                hasActiveSchedules: hasActiveSchedules
            )
        }

        // 3. Timed override
        let nowMs = Int64(now.timeIntervalSince1970 * 1000)
        if let timedMode = settings.timedMode,
           let untilMs = settings.timedUntilEpochMs,
           untilMs > nowMs {
            let remainingMin = max(1, Int(ceil(Double(untilMs - nowMs) / 60_000.0)))
            let untilDate = Date(timeIntervalSince1970: Double(untilMs) / 1000.0)
            let untilStr = timeFormatter.string(from: untilDate)
            let detail: String
            switch timedMode {
            case .appDnd:
                detail = "App-only DND active until \(untilStr) (\(formatRemaining(remainingMin)) left). Desk phone still rings."
            case .sendToVoicemail:
                detail = "Sending calls to voicemail until \(untilStr) (\(formatRemaining(remainingMin)) left)."
            }
            return CallAvailabilityStatus(
                effectiveMode: timedMode.handlingMode,
                headline: "\(timedMode.label) (Timed)",
                detail: detail,
                activeRuleName: nil,
                isManualOverride: false,
                isTimedOverride: true,
                timedRemainingMinutes: remainingMin,
                hasActiveSchedules: hasActiveSchedules
            )
        }

        // 4. Schedules
        if hasActiveSchedules {
            let matchedRules = enabledSchedules.filter { ruleMatches($0, at: now) }
            if let winningRule = highestPriorityMatch(matchedRules) {
                let windowStr = formatScheduleWindow(winningRule)
                return CallAvailabilityStatus(
                    effectiveMode: winningRule.action.handlingMode,
                    headline: "\(winningRule.action.label) — \(winningRule.name)",
                    detail: "Active schedule (\(windowStr)).",
                    activeRuleName: winningRule.name,
                    isManualOverride: false,
                    isTimedOverride: false,
                    timedRemainingMinutes: nil,
                    hasActiveSchedules: true
                )
            }

            // If there are Receive Calls schedules but none matched right now, apply off-schedule fallback
            let hasAcceptSchedules = enabledSchedules.contains { $0.action == .acceptCalls }
            if hasAcceptSchedules {
                let fallback = settings.offScheduleMode
                let detail: String
                switch fallback {
                case .acceptCalls:
                    detail = "Outside scheduled windows; fallback allows incoming calls."
                case .appDnd:
                    detail = "Outside work hours; LinkGo Voice is silenced while desk phones still ring."
                case .sendToVoicemail:
                    detail = "Outside work hours; incoming calls are routed to voicemail."
                }
                return CallAvailabilityStatus(
                    effectiveMode: fallback,
                    headline: fallback == .acceptCalls ? "Available (Off-Schedule)" : "Off-Schedule: \(fallback.label)",
                    detail: detail,
                    activeRuleName: nil,
                    isManualOverride: false,
                    isTimedOverride: false,
                    timedRemainingMinutes: nil,
                    hasActiveSchedules: true
                )
            }
        }

        return CallAvailabilityStatus(
            effectiveMode: .acceptCalls,
            headline: "Available for Calls",
            detail: hasActiveSchedules
                ? "No blocking schedule is active right now."
                : "Incoming SIP calls will ring LinkGo Voice.",
            activeRuleName: nil,
            isManualOverride: false,
            isTimedOverride: false,
            timedRemainingMinutes: nil,
            hasActiveSchedules: hasActiveSchedules
        )
    }

    private static func highestPriorityMatch(_ rules: [CallScheduleRule]) -> CallScheduleRule? {
        // Priority: sendToVoicemail > appDnd > acceptCalls
        if let vm = rules.first(where: { $0.action == .sendToVoicemail }) { return vm }
        if let dnd = rules.first(where: { $0.action == .appDnd }) { return dnd }
        return rules.first
    }

    static func ruleMatches(_ rule: CallScheduleRule, at date: Date) -> Bool {
        let cal = Calendar.current
        let comps = cal.dateComponents([.year, .month, .day, .hour, .minute], from: date)
        let currentMinutes = (comps.hour ?? 0) * 60 + (comps.minute ?? 0)
        let todayStart = cal.startOfDay(for: date)

        let start = max(0, min(1439, rule.startMinutes))
        let end = max(0, min(1439, rule.endMinutes))

        if start < end {
            // Same-day window
            guard currentMinutes >= start && currentMinutes < end else { return false }
            return dateMatchesRecurrence(rule, dayStart: todayStart, calendar: cal)
        } else if start > end {
            // Overnight window (e.g., 22:00 -> 06:00)
            if currentMinutes >= start {
                return dateMatchesRecurrence(rule, dayStart: todayStart, calendar: cal)
            } else if currentMinutes < end {
                guard let yesterdayStart = cal.date(byAdding: .day, value: -1, to: todayStart) else {
                    return false
                }
                return dateMatchesRecurrence(rule, dayStart: yesterdayStart, calendar: cal)
            }
            return false
        } else {
            // start == end means all day (24h)
            return dateMatchesRecurrence(rule, dayStart: todayStart, calendar: cal)
        }
    }

    private static func dateMatchesRecurrence(_ rule: CallScheduleRule, dayStart: Date, calendar: Calendar) -> Bool {
        switch rule.recurrence {
        case .specificDate:
            guard let targetDate = parseIsoDate(rule.specificDateIso) else { return false }
            return calendar.isDate(dayStart, inSameDayAs: targetDate)

        case .weekly:
            let isoDay = isoWeekday(for: dayStart, calendar: calendar)
            return rule.daysOfWeek.contains(isoDay)

        case .biweekly:
            let isoDay = isoWeekday(for: dayStart, calendar: calendar)
            guard rule.daysOfWeek.contains(isoDay) else { return false }
            let anchor = parseIsoDate(rule.anchorDateIso) ?? dayStart
            let anchorWeekStart = startOfIsoWeek(for: anchor, calendar: calendar)
            let candidateWeekStart = startOfIsoWeek(for: dayStart, calendar: calendar)
            let daysBetween = calendar.dateComponents([.day], from: anchorWeekStart, to: candidateWeekStart).day ?? 0
            let weeksBetween = daysBetween / 7
            return ((weeksBetween % 2) + 2) % 2 == 0
        }
    }

    /// Converts Calendar weekday (1=Sun, 2=Mon...7=Sat) to ISO weekday (1=Mon...7=Sun).
    static func isoWeekday(for date: Date, calendar: Calendar = .current) -> Int {
        let wd = calendar.component(.weekday, from: date)
        return wd == 1 ? 7 : (wd - 1)
    }

    private static func startOfIsoWeek(for date: Date, calendar: Calendar) -> Date {
        let startOfDay = calendar.startOfDay(for: date)
        let offset = isoWeekday(for: startOfDay, calendar: calendar) - 1
        return calendar.date(byAdding: .day, value: -offset, to: startOfDay) ?? startOfDay
    }

    static func formatMinutes(_ totalMinutes: Int) -> String {
        let clamped = max(0, min(1439, totalMinutes))
        let hour24 = clamped / 60
        let minute = clamped % 60
        let period = hour24 >= 12 ? "PM" : "AM"
        let hour12 = hour24 % 12 == 0 ? 12 : hour24 % 12
        return String(format: "%d:%02d %@", hour12, minute, period)
    }

    static func formatDays(_ isoDays: [Int]) -> String {
        let sorted = Array(Set(isoDays)).sorted()
        if sorted == [1, 2, 3, 4, 5, 6, 7] { return "Every day" }
        if sorted == [1, 2, 3, 4, 5] { return "Mon–Fri" }
        if sorted == [6, 7] { return "Sat–Sun" }
        let names = [1: "Mon", 2: "Tue", 3: "Wed", 4: "Thu", 5: "Fri", 6: "Sat", 7: "Sun"]
        return sorted.compactMap { names[$0] }.joined(separator: ", ")
    }

    static func formatScheduleWindow(_ rule: CallScheduleRule) -> String {
        let timePart = rule.startMinutes == rule.endMinutes
            ? "All Day"
            : "\(formatMinutes(rule.startMinutes))–\(formatMinutes(rule.endMinutes))"
        switch rule.recurrence {
        case .weekly:
            return "\(formatDays(rule.daysOfWeek)) · \(timePart)"
        case .biweekly:
            return "Biweekly \(formatDays(rule.daysOfWeek)) · \(timePart)"
        case .specificDate:
            let dateStr = rule.specificDateIso ?? "Selected Date"
            return "\(dateStr) · \(timePart)"
        }
    }

    static func formatRemaining(_ minutes: Int) -> String {
        if minutes < 60 { return "\(minutes)m" }
        let h = minutes / 60
        let m = minutes % 60
        return m == 0 ? "\(h)h" : "\(h)h \(m)m"
    }
}
