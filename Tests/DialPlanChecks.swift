import Foundation

@main struct DialPlanChecks {
    static func main() throws {
        let suite = "DialPlanChecks." + UUID().uuidString
        let defaults = UserDefaults(suiteName: suite)!
        defer { defaults.removePersistentDomain(forName: suite) }
        let fresh = DialPlanSettings.load(from: defaults)
        func target(_ input: String, _ settings: DialPlanSettings = DialPlanSettings()) -> String {
            DialPlanProcessor.resolve(input, settings: settings).resolvedTarget
        }
        for (input, expected) in [
            ("2035550123", "92035550123"),
            ("(203) 555-0123", "92035550123"),
            ("+1 (203) 555-0123", "92035550123"),
            ("1-203-555-0123", "92035550123"),
            ("tel:203-555-0123", "92035550123"),
            ("sip:2035550123@pbx.invalid", "92035550123"),
            ("9145550123", "99145550123"),
            ("9 914 555 0123", "99145550123"),
            ("9-203-555-0123", "92035550123")
        ] {
            precondition(target(input, fresh) == expected)
            precondition(target(expected, fresh) == expected, "Recents must not add a second prefix")
        }
        for input in ["", "361", "0362", "911", "988", "411", "*97", "#31#", "*672035550123",
                      "5550123", "123456", "555012345", "011442079460001", "+442079460001",
                      "user@pbx.invalid"] {
            precondition(target(input, fresh) == input, "Unexpected change to \(input)")
        }
        let legacy = DialPlanSettings(mode: .usa11Digit, defaultAreaCode: "914", outboundPrefix: "",
                                      allowShortExtensions: true, maxExtensionLength: 6)
        let encoder = JSONEncoder()
        defaults.set(try encoder.encode(legacy), forKey: "linkgo_dialplan_v1")
        var migrated = DialPlanSettings.load(from: defaults)
        precondition(migrated.maxExtensionLength == 6 && migrated.defaultAreaCode == "914")
        precondition(target("2035550123", migrated) == "92035550123")
        precondition(target("5550123", migrated) == "99145550123")
        precondition(target("95550123", migrated) == "99145550123")
        migrated.outboundPrefix = ""
        defaults.set(try encoder.encode(migrated), forKey: DialPlanSettings.storageKey)
        precondition(target("2035550123", DialPlanSettings.load(from: defaults)) == "2035550123")
        defaults.removeObject(forKey: DialPlanSettings.storageKey)
        defaults.set(try encoder.encode(migrated), forKey: "linkgo_dialplan_v1")
        precondition(target("2035550123", DialPlanSettings.load(from: defaults)) == "92035550123")
        for custom in [DialPlanSettings(mode: .usa10Digit, outboundPrefix: "8"),
                       DialPlanSettings(mode: .usa11Digit, outboundPrefix: "9"),
                       DialPlanSettings(mode: .rawDirect, outboundPrefix: ""),
                       DialPlanSettings(mode: .usaE164, outboundPrefix: "")] {
            defaults.removeObject(forKey: DialPlanSettings.storageKey)
            defaults.set(try encoder.encode(custom), forKey: "linkgo_dialplan_v1")
            precondition(DialPlanSettings.load(from: defaults) == custom)
        }
        print("Outside line, existing settings, redial, contacts, feature and extension checks passed")
    }
}
