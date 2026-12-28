import Foundation

/// A new Linphone leg has its own identity even before SIP assigns a Call-ID.
final class CallOwnership<Leg: AnyObject> {
    private(set) var current: Leg?
    private(set) var token = UUID()

    func claim(_ leg: Leg) -> Bool {
        if let current { return current === leg }
        current = leg
        token = UUID()
        return true
    }

    func release(_ leg: Leg) {
        if current === leg { current = nil }
    }
}
