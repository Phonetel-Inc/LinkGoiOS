import Foundation

enum DialPlanMode: String, CaseIterable, Codable, Identifiable {
    case usa11Digit = "USA_11_DIGIT"
    case usaE164 = "USA_E164"
    case usa10Digit = "USA_10_DIGIT"
    case rawDirect = "RAW_DIRECT"

    var id: String { rawValue }

    var label: String {
        switch self {
        case .usa11Digit: return "USA 1+10 (1NXXNXXXXXX)"
        case .usaE164: return "USA +1 E.164 (+1NXXNXXXXXX)"
        case .usa10Digit: return "USA 10-Digit (NXXNXXXXXX)"
        case .rawDirect: return "Off (Dial As Typed)"
        }
    }

    var shortLabel: String {
        switch self {
        case .usa11Digit: return "USA 1+10"
        case .usaE164: return "USA +1 E.164"
        case .usa10Digit: return "USA 10-Digit"
        case .rawDirect: return "Raw / Off"
        }
    }

}

struct DialPlanSettings: Codable, Equatable {
    var mode: DialPlanMode = .usa10Digit
    var defaultAreaCode: String = ""
    var outboundPrefix: String = "9"
    var allowShortExtensions: Bool = true
    var maxExtensionLength: Int = 5

    static let storageKey = "linkgo_dialplan_v2"

    static func load(from defaults: UserDefaults) -> DialPlanSettings {
        let decoder = JSONDecoder()
        if let data = defaults.data(forKey: storageKey) {
            return (try? decoder.decode(Self.self, from: data)) ?? Self()
        }
        guard let old = defaults.data(forKey: "linkgo_dialplan_v1"),
              var settings = try? decoder.decode(Self.self, from: old) else { return Self() }
        // Migrate the previous defaults once. Preserve explicit vendor rules
        // and allow clearing the prefix in the new settings.
        if (settings.mode == .usa11Digit || settings.mode == .usa10Digit) && settings.outboundPrefix.isEmpty {
            settings.mode = .usa10Digit
            settings.outboundPrefix = "9"
        }
        if let data = try? JSONEncoder().encode(settings) {
            defaults.set(data, forKey: storageKey)
        }
        return settings
    }

    var normalizedAreaCode: String {
        let digits = defaultAreaCode.filter(\.isNumber)
        return digits.count == 3 ? digits : ""
    }

    var normalizedPrefix: String {
        outboundPrefix.filter { $0.isNumber || $0 == "*" || $0 == "#" }
    }
}

struct DialPlanResult: Equatable {
    let rawInput: String
    let resolvedTarget: String
    let alternateTarget: String?
    let appliedRuleLabel: String
    let wasRewritten: Bool
}

enum DialPlanProcessor {
    /// Refer-To names the extension in the PBX domain. The existing dialog carries the REFER.
    static func transferURI(_ raw: String, domain: String, settings: DialPlanSettings) -> String? {
        let value = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !value.isEmpty, !value.contains(where: { $0.isNewline }) else { return nil }
        let lower = value.lowercased()
        if value.contains("@") {
            return lower.hasPrefix("sip:") || lower.hasPrefix("sips:") ? value : "sip:" + value
        }
        let isShortExtension = settings.allowShortExtensions && value.allSatisfy(\.isNumber)
            && value.count <= max(2, settings.maxExtensionLength)
        let user = isShortExtension ? value : resolve(value, settings: settings).resolvedTarget
        guard !user.isEmpty, !domain.isEmpty else { return nil }
        return (lower.hasPrefix("sips:") ? "sips:" : "sip:") + user + "@" + domain
    }

    static func resolve(_ rawInput: String, settings: DialPlanSettings) -> DialPlanResult {
        let trimmed = rawInput.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else {
            return DialPlanResult(
                rawInput: rawInput,
                resolvedTarget: "",
                alternateTarget: nil,
                appliedRuleLabel: "Empty",
                wasRewritten: false
            )
        }

        // Unwrap numeric SIP URIs like sip:303-555-1234@pbx.example.com into the user part for dial-plan formatting.
        let candidate = unwrapNumericSipUri(trimmed)

        // If still a full SIP URI (e.g., alice@example.com), leave untouched.
        if candidate.contains("@") {
            return DialPlanResult(
                rawInput: rawInput,
                resolvedTarget: candidate,
                alternateTarget: nil,
                appliedRuleLabel: "Direct SIP URI",
                wasRewritten: candidate != trimmed
            )
        }

        // Feature/star codes (*97, *67, #31#, etc.) bypass dial plan untouched.
        if candidate.hasPrefix("*") || candidate.hasPrefix("#") {
            return DialPlanResult(
                rawInput: rawInput,
                resolvedTarget: candidate,
                alternateTarget: nil,
                appliedRuleLabel: "PBX Feature Code",
                wasRewritten: false
            )
        }

        let hasLeadingPlus = candidate.hasPrefix("+")
        let digits = candidate.filter(\.isNumber)
        let prefix = settings.normalizedPrefix

        guard !digits.isEmpty else {
            return DialPlanResult(
                rawInput: rawInput,
                resolvedTarget: candidate,
                alternateTarget: nil,
                appliedRuleLabel: "Direct",
                wasRewritten: false
            )
        }

        // Emergency numbers (911, 988, 411, etc.) pass straight through
        if ["911", "988", "411", "611", "711", "811", "311", "211"].contains(digits) {
            return DialPlanResult(
                rawInput: rawInput,
                resolvedTarget: digits,
                alternateTarget: nil,
                appliedRuleLabel: "Service / Emergency Code",
                wasRewritten: digits != trimmed
            )
        }

        // Short internal PBX extensions (e.g. 101, 2001) bypass USA formatting
        if settings.allowShortExtensions && !hasLeadingPlus && digits.count <= max(2, settings.maxExtensionLength) {
            return DialPlanResult(
                rawInput: rawInput,
                resolvedTarget: digits,
                alternateTarget: nil,
                appliedRuleLabel: "Internal Extension (\(digits.count)-digit)",
                wasRewritten: digits != trimmed
            )
        }

        if settings.mode == .rawDirect {
            let direct = hasLeadingPlus ? "+\(digits)" : digits
            let withPrefix = (!prefix.isEmpty && !direct.hasPrefix(prefix) && !hasLeadingPlus) ? "\(prefix)\(direct)" : direct
            return DialPlanResult(
                rawInput: rawInput,
                resolvedTarget: withPrefix,
                alternateTarget: nil,
                appliedRuleLabel: prefix.isEmpty ? "Raw Direct" : "Raw + Prefix \(prefix)",
                wasRewritten: withPrefix != trimmed
            )
        }

        // Apply the default outside-line digit only to normalized US/Canada numbers.
        let domesticPrefixOnly = settings.mode == .usa10Digit && prefix == "9"
        // International numbers starting with 011 or +non-US
        if digits.hasPrefix("011") && digits.count > 10 {
            let target = domesticPrefixOnly ? digits : "\(prefix)\(digits)"
            return DialPlanResult(
                rawInput: rawInput,
                resolvedTarget: target,
                alternateTarget: "+\(digits.dropFirst(3))",
                appliedRuleLabel: "International (011)",
                wasRewritten: target != trimmed
            )
        }
        if hasLeadingPlus && !(digits.count == 11 && digits.hasPrefix("1")) {
            return DialPlanResult(
                rawInput: rawInput,
                resolvedTarget: "+\(digits)",
                alternateTarget: "011\(digits)",
                appliedRuleLabel: "International E.164",
                wasRewritten: "+\(digits)" != trimmed
            )
        }

        // A ten-digit number can start with the access digit (e.g. area code 914).
        // Strip a typed prefix only if a complete dialable number follows it.
        var workingDigits = digits
        if !hasLeadingPlus, !prefix.isEmpty, digits.hasPrefix(prefix), digits.count != 10 {
            let remainder = digits.dropFirst(prefix.count)
            if remainder.count == 10 || (remainder.count == 11 && remainder.first == "1") ||
                (remainder.count == 7 && !settings.normalizedAreaCode.isEmpty) {
                workingDigits = String(remainder)
            }
        }

        // 7-digit local number expansion with defaultAreaCode
        var expandedFrom7 = false
        if workingDigits.count == 7 && !settings.normalizedAreaCode.isEmpty {
            workingDigits = settings.normalizedAreaCode + workingDigits
            expandedFrom7 = true
        }

        // Normalize 10-digit or 11-digit NANP (USA/Canada)
        let nanp10: String?
        if workingDigits.count == 10 {
            nanp10 = workingDigits
        } else if workingDigits.count == 11 && workingDigits.hasPrefix("1") {
            nanp10 = String(workingDigits.dropFirst())
        } else {
            nanp10 = nil
        }

        guard let tenDigits = nanp10 else {
            let target = domesticPrefixOnly || digits.hasPrefix(prefix) ? digits : prefix + digits
            return DialPlanResult(
                rawInput: rawInput,
                resolvedTarget: target,
                alternateTarget: nil,
                appliedRuleLabel: "Unmatched Length",
                wasRewritten: target != trimmed
            )
        }

        let areaSuffix = expandedFrom7 ? " (+\(settings.normalizedAreaCode))" : ""
        switch settings.mode {
        case .usa11Digit:
            let primary = "\(prefix)1\(tenDigits)"
            let fallback = "\(prefix)\(tenDigits)"
            return DialPlanResult(
                rawInput: rawInput,
                resolvedTarget: primary,
                alternateTarget: fallback,
                appliedRuleLabel: "USA 1+10\(areaSuffix)",
                wasRewritten: primary != trimmed
            )

        case .usaE164:
            let primary = "+1\(tenDigits)"
            let fallback = "\(prefix)1\(tenDigits)"
            return DialPlanResult(
                rawInput: rawInput,
                resolvedTarget: primary,
                alternateTarget: fallback,
                appliedRuleLabel: "USA +1 E.164\(areaSuffix)",
                wasRewritten: primary != trimmed
            )

        case .usa10Digit:
            let primary = "\(prefix)\(tenDigits)"
            let fallback = "\(prefix)1\(tenDigits)"
            return DialPlanResult(
                rawInput: rawInput,
                resolvedTarget: primary,
                alternateTarget: fallback,
                appliedRuleLabel: "USA 10-Digit\(areaSuffix)",
                wasRewritten: primary != trimmed
            )

        case .rawDirect:
            return DialPlanResult(
                rawInput: rawInput,
                resolvedTarget: trimmed,
                alternateTarget: nil,
                appliedRuleLabel: "Raw Direct",
                wasRewritten: false
            )
        }
    }

    /// If input is `sip:303-555-1234@domain` and the user part is phone-like (digits/formatting),
    /// unwraps just the user part so the USA dial plan can normalize it cleanly.
    private static func unwrapNumericSipUri(_ input: String) -> String {
        let lower = input.lowercased()
        let stripped: String
        if lower.hasPrefix("sips:") {
            stripped = String(input.dropFirst(5))
        } else if lower.hasPrefix("sip:") {
            stripped = String(input.dropFirst(4))
        } else if lower.hasPrefix("tel:") {
            stripped = String(input.dropFirst(4))
        } else {
            return input
        }

        let userPart = stripped.split(separator: "@", maxSplits: 1).first.map(String.init) ?? stripped
        let allowedPhoneChars = CharacterSet(charactersIn: "0123456789+-(). *#")
        if !userPart.isEmpty,
           userPart.rangeOfCharacter(from: allowedPhoneChars.inverted) == nil,
           userPart.contains(where: \.isNumber) {
            return userPart
        }
        return stripped
    }
}
