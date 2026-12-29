import linphonesw
import Foundation
import SwiftUI
import Combine
import CallKit
import Network
import UIKit

@MainActor
final class LinkGoViewModel: ObservableObject, CallKitVoipDelegate, LinphoneSipBridgeDelegate {
    // MARK: - Published State

    @Published var accounts: [SipAccountConfig] = [] {
        didSet {
            let previous = oldValue.first(where: { $0.isActive }) ?? oldValue.first
            if let previous, let line = previous.connectionAccount.managedLine, line != activeAccount?.managedLine {
                removeDeviceBinding(previous.connectionAccount)
            }
        }
    }
    @Published var registrationState: SipRegistrationState = .noAccount
    @Published var activeCall: ActiveCallSession? = nil
    @Published var recents: [RecentCallItem] = []
    @Published var contacts: [LinkGoContact] = []
    @Published var sipLogEntries: [SipLogEntry] = []

    @Published var dialInput: String = ""
    @Published var lastDialedNumber: String = ""

    @Published var dialPlanSettings: DialPlanSettings = DialPlanSettings() {
        didSet { if hasFinishedInitialLoad { saveState() } }
    }
    @Published var vendorSettings: VendorNetworkSettings = VendorNetworkSettings() {
        didSet { if hasFinishedInitialLoad { saveState() } }
    }
    @Published var themeMode: AppThemeMode = .system {
        didSet { if hasFinishedInitialLoad { saveState() } }
    }
    @Published var cellularCallPolicy: CellularCallPolicy = .holdAndResume {
        didSet { if hasFinishedInitialLoad { saveState() } }
    }
    @Published var busyOnCellularCall: Bool = false {
        didSet { if hasFinishedInitialLoad { saveState() } }
    }
    @Published var keypadTonesEnabled: Bool = true {
        didSet { if hasFinishedInitialLoad { saveState() } }
    }
    @Published var backgroundStandbyEnabled: Bool = true {
        didSet {
            guard hasFinishedInitialLoad else { return }
            saveState()
            guard let account = activeAccount, account.managedLine != nil else { return }
            if backgroundStandbyEnabled { enrollGatewayIfReady() } else { removeDeviceBinding(account) }
        }
    }
    @Published var showTroubleshootingInfo: Bool = false {
        didSet { if hasFinishedInitialLoad { saveState() } }
    }
    @Published var syncPhoneContactsEnabled: Bool = false {
        didSet { if hasFinishedInitialLoad { saveState() } }
    }
    @Published var callAvailabilitySettings: CallAvailabilitySettings = CallAvailabilitySettings() {
        didSet {
            refreshCallAvailabilityStatus()
            if hasFinishedInitialLoad { saveState() }
        }
    }
    @Published var callAvailabilityStatus: CallAvailabilityStatus = .available

    @Published var isVendorUnlocked: Bool = false
    @Published var isDiagnosticCapturing: Bool = false
    @Published var diagnosticStats: DiagnosticCaptureStats = DiagnosticCaptureStats()
    @Published var pendingDiagnosticBundle: DiagnosticBundleResult? = nil
    @Published var voipPushToken: String = ""

    @Published var isTestingStun: Bool = false
    @Published var lastStunResult: StunResult? = nil
    @Published var lastStunError: String? = nil

    @Published var bannerMessage: String? = nil
    @Published var showCallAvailabilitySheet: Bool = false

    // MARK: - Private Services & Timers

    private let diagnosticManager = DiagnosticCaptureManager()
    private var vendorLockTask: Task<Void, Never>?
    private var telemetryTask: Task<Void, Never>?
    private var availabilityTask: Task<Void, Never>?
    private var diagnosticTask: Task<Void, Never>?

    private var pendingFallbackTarget: String?
    private var pendingFallbackDomain: String?
    private var pendingFallbackTransport: SipTransportProtocol = .udp
    private var pendingFallbackPort: Int = 5060
    private var hasAnsweredCurrentIncomingCall = false
    private var hasLoggedCurrentCallId: UUID?
    private var hasFinishedInitialLoad = false

    private let defaults = UserDefaults.standard
    private enum StorageKey {
        static let recents = "linkgo_recents_v1"
        static let contacts = "linkgo_contacts_v1"
        static let vendor = "linkgo_vendor_v1"
        static let theme = "linkgo_theme_v1"
        static let cellularPolicy = "linkgo_cellular_policy_v1"
        static let busyOnCell = "linkgo_busy_on_cell_v1"
        static let keypadTones = "linkgo_keypad_tones_v1"
        static let backgroundStandby = "linkgo_background_standby_v1"
        static let troubleshooting = "linkgo_show_troubleshooting_v1"
        static let syncContacts = "linkgo_sync_contacts_v1"
        static let availability = "linkgo_call_availability_v1"
        static let lastDialed = "linkgo_last_dialed_v1"
    }

    init() {
        #if DEBUG
        RegistrationHistory.printPreviousSessionEvents()
        #endif
        RegistrationHistory.record("App launched")
        loadState()
        hasFinishedInitialLoad = true
        refreshCallAvailabilityStatus()

        CallKitAndPushManager.shared.delegate = self
        CallKitAndPushManager.shared.registerForVoipPush()
        LinphoneSipBridge.shared.delegate = self

        startAvailabilityTimer()
        monitorRegistrationPath()

        if activeAccount != nil {
            registerActiveAccount()
        }
    }

    var activeAccount: SipAccountConfig? {
        (accounts.first(where: { $0.isActive }) ?? accounts.first)?.connectionAccount
    }

    var sortedContacts: [LinkGoContact] {
        contacts.sorted { lhs, rhs in
            if lhs.isFavorite != rhs.isFavorite {
                return lhs.isFavorite && !rhs.isFavorite
            }
            return lhs.name.localizedCaseInsensitiveCompare(rhs.name) == .orderedAscending
        }
    }

    // MARK: - Scene Phase & Connectivity Lifecycle

    private var registrationWanted = false
    private var registrationRetry: Task<Void, Never>?
    private var retryAttempt = 0
    private var lease: RegistrationLease?
    private var lastStandbyCheck: Date?
    private var registrationTask: UIBackgroundTaskIdentifier = .invalid
    private var registrationTimeout: Task<Void, Never>?
    private let pathMonitor = NWPathMonitor()
    private var registrationPath: RegistrationRoute?
    private var pendingHandoff = false
    private var backgroundSince: Date?
    private var registrationBlocked = false

    // Monitor the route in use, not the list of interfaces available to the phone.
    // A Wi-Fi/cellular handoff can leave Linphone's reachability boolean unchanged.
    private func monitorRegistrationPath() {
        pathMonitor.pathUpdateHandler = { [weak self] path in
            let route: RegistrationRoute
            if path.status != .satisfied { route = .offline }
            else if path.usesInterfaceType(.wifi) { route = .wifi }
            else if path.usesInterfaceType(.cellular) { route = .cellular }
            else if path.usesInterfaceType(.wiredEthernet) { route = .ethernet }
            else { route = .other }
            DispatchQueue.main.async { self?.registrationPathChanged(to: route) }
        }
        pathMonitor.start(queue: .main)
    }

    private func registrationPathChanged(to route: RegistrationRoute) {
        let previous = registrationPath
        registrationPath = route
        guard previous != route, registrationWanted, !registrationBlocked else { return }
        RegistrationHistory.record("Network path " + route.rawValue)
        guard route.isHandoff(from: previous),
              backgroundSince == nil || (backgroundStandbyEnabled && activeAccount?.linkGoGateway != true) else { return }
        pendingHandoff = true
        // Allow Linphone's own path recovery to succeed first. An OK cancels this fallback.
        if registrationRetry == nil { scheduleRecovery(after: 3) }
    }

    // Only protect an actual REGISTER transaction. Never chain idle background tasks.
    private func finishRegistrationInBackground() {
        guard registrationTask == .invalid else { return }
        registrationTask = UIApplication.shared.beginBackgroundTask(withName: "Finish SIP registration") { [weak self] in
            self?.endRegistrationTask()
        }
        guard registrationTask != .invalid else { return }
        registrationTimeout = Task { @MainActor [weak self] in
            do { try await Task.sleep(for: .seconds(12)) } catch { return }
            self?.endRegistrationTask()
        }
    }

    private func endRegistrationTask() {
        registrationTimeout?.cancel()
        registrationTimeout = nil
        guard registrationTask != .invalid else { return }
        let task = registrationTask
        registrationTask = .invalid
        UIApplication.shared.endBackgroundTask(task)
    }

    private func checkRegistrationDeadline() {
        let now = Date()
        if let lastStandbyCheck {
            let gap = Int(now.timeIntervalSince(lastStandbyCheck))
            if gap > 35 { RegistrationHistory.record("Standby check gap \(gap)s (expected 15s)") }
            self.lastStandbyCheck = now
        }
        guard registrationWanted, !registrationBlocked, activeAccount?.linkGoGateway != true,
              backgroundSince == nil || backgroundStandbyEnabled,
              registrationRetry == nil, registrationState.isRegistered, let lease,
              lease.overdue(at: now) || pendingHandoff else { return }
        refreshIdleLine(reason: pendingHandoff ? "Network change" : "Late renewal")
    }

    private func resetRecovery() {
        endRegistrationTask()
        pendingHandoff = false
        registrationRetry?.cancel()
        registrationRetry = nil
        retryAttempt = 0
        registrationBlocked = false
    }

    private func scheduleRecovery(after seconds: Int) {
        guard registrationWanted, !registrationBlocked, let id = activeAccount?.id else { return }
        registrationRetry?.cancel()
        registrationRetry = Task { @MainActor [weak self] in
            do { try await Task.sleep(for: .seconds(seconds)) } catch { return }
            guard let self, self.registrationWanted, !self.registrationBlocked,
                  self.activeAccount?.id == id else { return }
            self.registrationRetry = nil
            self.refreshIdleLine(reason: self.pendingHandoff ? "Network change" : "Recovery")
        }
    }

    private func refreshIdleLine(reason: String, finishingBeforeLock: Bool = false) {
        let bridge = LinphoneSipBridge.shared
        guard registrationWanted, !registrationBlocked, activeAccount != nil,
              RegistrationPolicy.canRefresh(isBusy: activeCall != nil || bridge.hasActiveSipCall(),
                                            reachable: bridge.canRefresh, registering: bridge.registrationInProgress)
        else { return }
        registrationRetry?.cancel()
        registrationRetry = nil
        if finishingBeforeLock { finishRegistrationInBackground() }
        RegistrationHistory.record(reason + " refresh requested")
        bridge.refreshRegistration(grantedSeconds: activeAccount?.linkGoGateway == true ? nil : lease?.granted)
    }

    nonisolated func didChangeSipReachability(_ reachable: Bool) {
        Task { @MainActor in
            RegistrationHistory.record(reachable ? "SIP network available" : "SIP network unavailable")
            self.registrationRetry?.cancel()
            self.registrationRetry = nil
            guard self.registrationWanted, let account = self.activeAccount else { return }
            if !reachable {
                self.lease = nil
                self.endRegistrationTask()
                self.registrationState = .error(accountLabel: account.label, message: "Network unavailable")
            } else if !self.registrationState.isRegistered || self.pendingHandoff {
                // Linphone handles reconnection first. A successful callback cancels this fallback.
                self.scheduleRecovery(after: 4)
            }
        }
    }

    private func resumeRegistrationIfNeeded() {
        guard registrationWanted, activeAccount != nil else { return }
        refreshIdleLine(reason: "Resume")
    }

    func handleScenePhaseChange(_ phase: ScenePhase) {
        switch phase {
        case .active:
            let elapsed = max(0, Int(-(backgroundSince?.timeIntervalSinceNow ?? 0)))
            RegistrationHistory.record("Foreground after \(elapsed)s in background")
            endRegistrationTask()
            if let lastStandbyCheck {
                RegistrationHistory.record("Last standby check \(max(0, Int(-lastStandbyCheck.timeIntervalSinceNow)))s ago")
                if let lease { RegistrationHistory.record(lease.summary(at: Date())) }
            }
            let justRecovered = lease?.renewedDuringWake(backgroundSince: backgroundSince, now: Date()) == true
            lastStandbyCheck = nil
            backgroundSince = nil
            refreshCallAvailabilityStatus()
            if syncPhoneContactsEnabled {
                Task { await syncPhoneContactsNow(silent: true) }
            }
            guard activeAccount != nil else { return }
            // Never tear down and re-create the Linphone account while a call is active.
            if activeCall != nil || LinphoneSipBridge.shared.hasActiveSipCall() {
                appendLog(.sys, "App foregrounded during active call — preserving SIP session")
                return
            }
            if justRecovered, registrationState.isRegistered, !pendingHandoff, activeAccount?.linkGoGateway != true {
                RegistrationHistory.record("Registration already renewed on wake")
                return
            }
            if elapsed > 0 || lease == nil || !registrationState.isRegistered { resumeRegistrationIfNeeded() }

        case .background:
            backgroundSince = Date()
            RegistrationHistory.record("Background, standby " + (backgroundStandbyEnabled ? "enabled" : "disabled"))
            if backgroundStandbyEnabled {
                let bridge = LinphoneSipBridge.shared
                guard registrationWanted, !registrationBlocked, activeCall == nil, !bridge.hasActiveSipCall() else { return }
                lastStandbyCheck = Date()
                if let lease { RegistrationHistory.record(lease.summary(at: Date())) }
                if bridge.registrationInProgress {
                    finishRegistrationInBackground()
                } else if registrationState.isRegistered, lease?.shouldRenewBeforeLock(at: Date()) == true || pendingHandoff {
                    refreshIdleLine(reason: "Before suspension", finishingBeforeLock: true)
                }
                appendLog(.sys, "Standby requested. iOS may suspend direct SIP while locked.")
            } else if activeCall == nil {
                appendLog(.sys, "Entered background — background standby disabled")
            }

        default:
            break
        }
    }

    @Published var pendingProvisioning: SipAccountConfig?

    func handleIncomingDeepLink(_ url: URL) {
        guard let imported = AccountQrCodec.decode(url.absoluteString) else {
            showBanner("Invalid LinkGo provisioning link")
            return
        }
        guard pendingProvisioning == nil, activeCall == nil else {
            showBanner("Finish the current call or import before opening another link.")
            return
        }
        pendingProvisioning = imported
    }

    // MARK: - Vendor Mode (auto-locks after 5 min)

    func unlockVendorMode(with code: String) -> Bool {
        guard VendorNetworkSettings.verifyVendorCode(code) else { return false }
        isVendorUnlocked = true
        appendLog(.sys, "Vendor Mode unlocked")
        vendorLockTask?.cancel()
        vendorLockTask = Task {
            try? await Task.sleep(for: .seconds(300))
            guard !Task.isCancelled else { return }
            self.lockVendorMode()
        }
        return true
    }

    func lockVendorMode() {
        vendorLockTask?.cancel()
        isVendorUnlocked = false
        appendLog(.sys, "Vendor Mode locked")
    }

    func applyVendorNetworkSettings() {
        saveState()
        appendLog(.sys, "Applied Vendor network settings (localPort=\(vendorSettings.localSipPort), keepAlive=\(vendorSettings.keepAliveIntervalSec)s, stun=\(vendorSettings.stunEnabled ? vendorSettings.stunServer : "off"))")
        if activeCall == nil && activeAccount != nil {
            registerActiveAccount()
        }
        showBanner("Vendor network settings applied")
    }

    func testStunServer(_ overrideServer: String? = nil) {
        let candidate = (overrideServer ?? vendorSettings.stunServer).trimmingCharacters(in: .whitespacesAndNewlines)
        let target = candidate.isEmpty ? "stun.l.google.com:19302" : candidate
        isTestingStun = true
        lastStunError = nil
        appendLog(.sys, "Testing STUN server \(target)...")

        Task {
            do {
                let result = try await StunClient.testBinding(server: target)
                self.lastStunResult = result
                self.lastStunError = nil
                self.isTestingStun = false
                self.appendLog(.rx, "STUN mapped endpoint: \(result.endpointString) (\(result.latencyMs)ms)")
                self.showBanner("STUN OK: \(result.endpointString) (\(result.latencyMs)ms)")
            } catch {
                self.lastStunResult = nil
                self.lastStunError = error.localizedDescription
                self.isTestingStun = false
                self.appendLog(.err, "STUN test failed: \(error.localizedDescription)")
            }
        }
    }

    func wakeAndReregister() {
        guard activeAccount != nil else {
            showBanner("No SIP account configured")
            return
        }
        appendLog(.sys, "Manual Wake & Re-Register triggered")
        if activeCall != nil {
            LinphoneSipBridge.shared.refreshRegistration()
        } else {
            registerActiveAccount()
        }
        showBanner("Re-registering SIP line...")
    }

    // MARK: - Accounts Management

    private let accountStore = AccountStorage(defaults: .standard, credentials: KeychainCredentialStore())
    @Published private(set) var unavailableCredentials = Set<UUID>()
    @Published private(set) var accountLoadFailed = false

    private func readAccounts() {
        do {
            let loaded = try accountStore.load()
            accounts = loaded.accounts
            unavailableCredentials = loaded.unavailable
            #if DEBUG
            // Update only the original 362 lab pairing, retaining its ID and Keychain item.
            if let index = accounts.firstIndex(where: {
                $0.linkGoGateway == true && $0.username == "362" &&
                $0.domain == "192.168.0.5" && $0.port == 15062 && $0.transport == .udp &&
                $0.outboundProxy.isEmpty && $0.password.count == 48 && $0.password.allSatisfy({ $0.isHexDigit })
            }) {
                accounts[index].domain = MobilePilot.host
                accounts[index].port = MobilePilot.port
                accounts[index].transport = .tls
                try accountStore.commit(accounts)
            }
            #endif
            accountLoadFailed = false
        } catch {
            accountLoadFailed = true
        }
    }

    func retryAccountLoad() {
        guard activeCall == nil else { return }
        let shouldRegister = accountLoadFailed || activeAccount.map { unavailableCredentials.contains($0.id) } == true
        readAccounts()
        if shouldRegister && !accountLoadFailed { registerActiveAccount() }
    }

    func activateManaged(_ input: SipAccountConfig) async -> String? {
        guard !accountLoadFailed, activeCall == nil else { return "Finish the call or retry loading accounts first." }
        guard backgroundStandbyEnabled else { return "Enable Background Standby in Vendor Settings first." }
        guard let login = ManagedLogin(input),
              let url = URL(string: "https://\(ManagedPairing.host)/v2/activate") else {
            return "Check the PBX IPv4 address, UDP port, extension, login and password. Managed lines require direct UDP settings without a proxy."
        }
        let original = accounts
        var request = URLRequest(url: url, timeoutInterval: 18)
        request.httpMethod = "POST"
        request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        request.setValue("no-store", forHTTPHeaderField: "Cache-Control")
        do {
            request.httpBody = try JSONEncoder().encode(login)
            let (data, status) = try await GatewayNoRedirect.send(request)
            guard !Task.isCancelled, original == accounts, backgroundStandbyEnabled else {
                return "Setup changed. Please try again."
            }
            if status == 403 { return "Check your PBX address, port, extension and password. Your administrator can confirm the PBX address." }
            if status == 409 {
                #if DEBUG
                return "This Xcode Debug build uses sandbox push. For a production site, open the TestFlight or Release Testing build. For a sandbox site, check whether a SIP phone already uses this extension."
                #else
                return "Ask your administrator to check that the site uses production push and that this extension isn't assigned to a SIP phone."
                #endif
            }
            if status == 429 { return "Too many sign-in attempts. Wait a minute before trying again." }
            if status == 503 { return "LinkGo couldn’t confirm your PBX registration. Try again shortly." }
            guard status == 200, data.count <= 1024,
                  let pairing = try? JSONDecoder().decode(ManagedPairing.self, from: data), pairing.valid else {
                return "Managed setup is unavailable. No changes were saved."
            }
            guard !accounts.contains(where: { $0.managedLine == pairing.user && $0.id != input.id }) else {
                return "This managed line already exists. Edit the saved account instead."
            }
            var saved = input
            // Re-entering the actual PBX login upgrades the pilot in place.
            if pairing.user == ManagedPairing.pilotID,
               let original = accounts.first(where: { $0.isOriginalPilot }),
               !accounts.contains(where: { $0.id == input.id }) {
                saved.id = original.id
            }
            saved.managedLine = pairing.user
            saved.managedSecret = pairing.secret
            if saved.label.isEmpty { saved.label = "Extension " + saved.username }
            return saveAccount(saved)
        } catch {
            return "Couldn’t connect securely to LinkGo. No changes were saved."
        }
    }

    /// Return a message to the presenting form so failed edits remain available for retry.
    func saveAccount(_ account: SipAccountConfig) -> String? {
        guard !accountLoadFailed else { return "Retry loading accounts before saving changes." }
        guard activeCall == nil else { return "Finish the call before changing accounts." }
        guard !unavailableCredentials.contains(account.id) || !account.password.isEmpty else {
            return "The saved password was unavailable. Retry loading accounts or re-enter the password."
        }
        do {
            accounts = try accountStore.save(account, in: accounts)
        } catch {
            return "Couldn’t save the password in Keychain. Unlock the iPhone and try again. Your account hasn’t changed."
        }
        unavailableCredentials.remove(account.id)
        registerActiveAccount()
        return nil
    }

    func setActiveAccount(_ account: SipAccountConfig) {
        guard activeCall == nil, accounts.contains(where: { $0.id == account.id }) else { return }
        guard !accountLoadFailed, !unavailableCredentials.contains(account.id) else {
            showBanner("Retry loading this account’s password first.")
            return
        }
        var updated = accounts
        for idx in updated.indices { updated[idx].isActive = updated[idx].id == account.id }
        do { try accountStore.commit(updated) }
        catch { showBanner("Couldn’t change the active account."); return }
        accounts = updated
        registerActiveAccount()
    }

    func deleteAccount(_ account: SipAccountConfig) {
        guard isVendorUnlocked else {
            showBanner("Unlock Vendor Mode to delete SIP accounts")
            return
        }
        guard !accountLoadFailed, activeCall == nil else { return }
        let wasActive = activeAccount?.id == account.id
        var updated = accounts.filter { $0.id != account.id }
        if wasActive, !updated.isEmpty { updated[0].isActive = true }
        do { try accountStore.commit(updated, deleting: account.id) }
        catch {
            showBanner("Keychain couldn’t remove the password. Account kept. Unlock and retry.")
            return
        }
        accounts = updated
        unavailableCredentials.remove(account.id)

        if activeAccount == nil {
            registrationWanted = false
            resetRecovery()
            LinphoneSipBridge.shared.unregister()
            registrationState = .noAccount
        } else if wasActive {
            if let next = activeAccount, unavailableCredentials.contains(next.id) {
                LinphoneSipBridge.shared.unregister()
            }
            registerActiveAccount()
        }
    }

    func registerActiveAccount() {
        gatewayEnrollment?.cancel()
        guard let account = activeAccount else {
            registrationState = .noAccount
            return
        }
        guard !accountLoadFailed, !unavailableCredentials.contains(account.id) else {
            registrationWanted = false
            resetRecovery()
            registrationState = .error(accountLabel: account.label, message: "Password unavailable. Retry in Accounts.")
            return
        }
        registrationWanted = true
        resetRecovery()
        lease = nil
        if let registrationPath { RegistrationHistory.record("Network path " + registrationPath.rawValue) }
        RegistrationHistory.record("Register \(account.transport.rawValue), requested expiry \(max(30, account.registerIntervalSec))s")
        registrationState = .registering(accountLabel: account.label)
        LinphoneSipBridge.shared.configureAndRegister(
            account: account,
            vendorSettings: vendorSettings,
            voipTokenHex: account.linkGoGateway == true ? "" : voipPushToken
        )
    }

    func unregisterActiveAccount() {
        guard let account = activeAccount else { return }
        if account.managedLine != nil { removeDeviceBinding(account) }
        registrationWanted = false
        resetRecovery()
        lease = nil
        lastStandbyCheck = nil
        RegistrationHistory.record("Manual unregister")
        LinphoneSipBridge.shared.unregister()
        registrationState = .unregistered(accountLabel: account.label)
        showBanner("Unregistered \(account.displayName(vendor: isVendorUnlocked))")
    }

    // MARK: - Call Availability (DND / Send to Voicemail / Schedules)

    func refreshCallAvailabilityStatus() {
        // Automatically clear expired timed overrides
        let nowMs = Int64(Date().timeIntervalSince1970 * 1000)
        if let untilMs = callAvailabilitySettings.timedUntilEpochMs, untilMs <= nowMs {
            callAvailabilitySettings.timedMode = nil
            callAvailabilitySettings.timedUntilEpochMs = nil
        }
        callAvailabilityStatus = CallAvailabilityEvaluator.evaluate(settings: callAvailabilitySettings)
    }

    func toggleQuickDnd() {
        if callAvailabilitySettings.manualDndEnabled {
            callAvailabilitySettings.manualDndEnabled = false
            showBanner("Do Not Disturb turned off")
        } else {
            callAvailabilitySettings.manualDndEnabled = true
            callAvailabilitySettings.manualSendToVoicemailEnabled = false
            showBanner("App-only DND enabled — desk phone still rings")
        }
    }

    func setManualDnd(_ enabled: Bool) {
        callAvailabilitySettings.manualDndEnabled = enabled
        if enabled {
            callAvailabilitySettings.manualSendToVoicemailEnabled = false
        }
    }

    func setManualSendToVoicemail(_ enabled: Bool) {
        callAvailabilitySettings.manualSendToVoicemailEnabled = enabled
        if enabled {
            callAvailabilitySettings.manualDndEnabled = false
        }
    }

    func startTimedAvailability(mode: TimedAvailabilityMode, durationMinutes: Int) {
        let clamped = max(1, durationMinutes)
        let untilMs = Int64(Date().addingTimeInterval(Double(clamped) * 60.0).timeIntervalSince1970 * 1000)
        callAvailabilitySettings.manualDndEnabled = false
        callAvailabilitySettings.manualSendToVoicemailEnabled = false
        callAvailabilitySettings.timedMode = mode
        callAvailabilitySettings.timedUntilEpochMs = untilMs
        showBanner("\(mode.label) set for \(CallAvailabilityEvaluator.formatRemaining(clamped))")
    }

    func clearTimedAvailability() {
        callAvailabilitySettings.timedMode = nil
        callAvailabilitySettings.timedUntilEpochMs = nil
        showBanner("Timed availability cleared")
    }

    func clearAllAvailabilityOverrides() {
        callAvailabilitySettings.manualDndEnabled = false
        callAvailabilitySettings.manualSendToVoicemailEnabled = false
        callAvailabilitySettings.timedMode = nil
        callAvailabilitySettings.timedUntilEpochMs = nil
        showBanner("Overrides cleared")
    }

    func upsertScheduleRule(_ rule: CallScheduleRule) {
        if let idx = callAvailabilitySettings.schedules.firstIndex(where: { $0.id == rule.id }) {
            callAvailabilitySettings.schedules[idx] = rule
        } else {
            callAvailabilitySettings.schedules.append(rule)
        }
    }

    func deleteScheduleRule(id: UUID) {
        callAvailabilitySettings.schedules.removeAll { $0.id == id }
    }

    func toggleScheduleRule(id: UUID) {
        guard let idx = callAvailabilitySettings.schedules.firstIndex(where: { $0.id == id }) else { return }
        callAvailabilitySettings.schedules[idx].enabled.toggle()
    }

    // MARK: - Calling Flow (Outgoing, Incoming, Transfer, Hold, Mute, DTMF)

    func placeCall(rawInput: String) {
        let trimmed = rawInput.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return }

        guard let account = activeAccount else {
            showBanner("Configure a SIP account first")
            return
        }

        if activeCall != nil {
            showBanner("Finish your current call before placing another")
            return
        }

        let resolved = DialPlanProcessor.resolve(trimmed, settings: dialPlanSettings)
        let target = resolved.resolvedTarget
        guard !target.isEmpty else { return }

        lastDialedNumber = trimmed
        saveState()

        CallKitAndPushManager.shared.ensureMicrophonePermission { [weak self] granted in
            guard let self = self else { return }
            guard granted else {
                self.showBanner("Microphone permission is required for VoIP calls")
                return
            }

            guard self.activeCall == nil, !LinphoneSipBridge.shared.hasActiveSipCall() else {
                self.showBanner("Finish your current call before placing another")
                return
            }
            let callUUID = UUID()
            let displayName = self.resolveContactName(for: trimmed) ?? self.resolveContactName(for: target) ?? trimmed
            let sipUri = target.contains("@") ? "sip:\(target)" : "sip:\(target)@\(account.domain)"

            self.pendingFallbackTarget = resolved.alternateTarget
            self.pendingFallbackDomain = account.domain
            self.pendingFallbackTransport = account.transport
            self.pendingFallbackPort = account.port
            self.hasAnsweredCurrentIncomingCall = false
            self.hasLoggedCurrentCallId = nil

            let session = ActiveCallSession(
                id: callUUID,
                remoteUri: sipUri,
                remoteDisplayName: displayName,
                direction: .outbound,
                state: .dialing,
                startTime: Date(),
                statusDetail: resolved.wasRewritten ? "Dial Plan: \(resolved.appliedRuleLabel)" : "Calling..."
            )
            self.activeCall = session

            CallKitAndPushManager.shared.reportOutgoingCall(uuid: callUUID, handle: target, displayName: displayName)

            let recordPath = self.isDiagnosticCapturing
                ? self.diagnosticManager.allocateCallRecordingFile()?.path
                : nil

            let started = LinphoneSipBridge.shared.startCall(
                dialedTarget: target,
                domain: account.domain,
                transport: account.transport,
                port: account.port,
                recordFilePath: recordPath
            )
            self.activeCall?.sipLeg = LinphoneSipBridge.shared.currentLeg
            if !started || self.activeCall?.sipLeg == nil {
                CallKitAndPushManager.shared.endCall(uuid: callUUID, isRemote: true, reason: .failed)
                self.recordRecentCallIfNeeded(for: session, outcome: .failed)
                self.activeCall = nil
                self.showBanner("Unable to initiate SIP call")
            }
        }
    }

    func answerIncomingCall() {
        guard let call = activeCall, call.state == .incoming else { return }
        CallKitAndPushManager.shared.ensureMicrophonePermission { [weak self] granted in
            guard let self = self else { return }
            guard granted else {
                self.showBanner("Microphone permission required to answer")
                return
            }
            guard self.activeCall?.id == call.id, self.activeCall?.state == .incoming else { return }
            CallKitAndPushManager.shared.requestAnswerCall(uuid: call.id)
            self.performSipAnswerIfNeeded()
        }
    }

    private func performSipAnswerIfNeeded() {
        guard !hasAnsweredCurrentIncomingCall else { return }
        if gatewayTimeout != nil && activeCall?.callId.isEmpty == true {
            answerAfterInvite = true
            return
        }
        hasAnsweredCurrentIncomingCall = true

        let recordPath = isDiagnosticCapturing
            ? diagnosticManager.allocateCallRecordingFile()?.path
            : nil

        let ok = LinphoneSipBridge.shared.acceptIncomingCall(leg: activeCall?.sipLeg, recordFilePath: recordPath)
        if ok {
            activeCall?.state = .connected
            if activeCall?.connectedTime == nil {
                activeCall?.connectedTime = Date()
            }
            startTelemetryTimer()
        } else {
            hasAnsweredCurrentIncomingCall = false
        }
    }

    func declineIncomingCall() {
        guard let call = activeCall else { return }
        LinphoneSipBridge.shared.declineIncomingCall(leg: call.sipLeg)
        recordRecentCallIfNeeded(for: call, outcome: .declined)
        CallKitAndPushManager.shared.endCall(uuid: call.id, isRemote: false)
        cleanupAfterCallEnded()
    }

    func hangupCall() {
        guard let call = activeCall else { return }
        if call.state == .incoming {
            declineIncomingCall()
            return
        }

        let outcome: CallOutcome = call.connectedTime != nil ? .connected : .noAnswer
        LinphoneSipBridge.shared.hangupActiveCall(leg: call.sipLeg)
        recordRecentCallIfNeeded(for: call, outcome: outcome)
        CallKitAndPushManager.shared.endCall(uuid: call.id, isRemote: false)
        cleanupAfterCallEnded()
    }

    private var transferTimeout: Task<Void, Never>?

    nonisolated func didChangeTransferState(callId: String, state: Call.State) {
        Task { @MainActor in
            guard let call = self.activeCall, call.isTransferring,
                  call.callId.isEmpty || call.callId == callId else { return }
            switch state {
            case .OutgoingRinging:
                self.activeCall?.statusDetail = "Transfer destination ringing…"
                return
            case .Connected:
                self.activeCall?.statusDetail = "Call transferred"
                self.showBanner("Call transferred")
            case .Error, .End, .Released:
                self.activeCall?.statusDetail = "Transfer failed"
                self.showBanner("Transfer failed")
            default: return
            }
            self.transferTimeout?.cancel()
            self.activeCall?.isTransferring = false
        }
    }

    func transferActiveCall(to rawTarget: String) {
        let trimmed = rawTarget.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty, let account = activeAccount, let call = activeCall,
              !call.isTransferring, call.connectedTime != nil else { return }
        guard let referURI = DialPlanProcessor.transferURI(trimmed, domain: account.domain, settings: dialPlanSettings)
        else { showBanner("Invalid transfer destination"); return }

        activeCall?.isTransferring = true
        activeCall?.statusDetail = "Transfer requested"
        let ok = LinphoneSipBridge.shared.transferCall(to: referURI, callId: call.callId)
        if ok {
            showBanner("Transfer requested")
            transferTimeout?.cancel()
            transferTimeout = Task { @MainActor [weak self] in
                do { try await Task.sleep(for: .seconds(60)) } catch { return }
                guard let self, self.activeCall?.id == call.id, self.activeCall?.isTransferring == true else { return }
                LinphoneSipBridge.shared.expireTransfer()
                self.activeCall?.isTransferring = false
                self.activeCall?.statusDetail = "Transfer unconfirmed"
                self.showBanner("No transfer confirmation received")
            }
        } else {
            activeCall?.isTransferring = false
            activeCall?.statusDetail = "Transfer failed"
            showBanner("Unable to transfer call")
        }
    }

    func toggleMute() {
        guard var call = activeCall else { return }
        call.isMuted.toggle()
        activeCall = call
        LinphoneSipBridge.shared.setMicrophoneMuted(call.isMuted)
        CallKitAndPushManager.shared.setMuted(uuid: call.id, isMuted: call.isMuted)
    }

    func toggleHold() {
        guard var call = activeCall else { return }
        call.isOnHold.toggle()
        call.isPausedForCellular = false
        call.state = call.isOnHold ? .onHold : .connected
        activeCall = call
        LinphoneSipBridge.shared.setCallHeld(call.isOnHold)
        CallKitAndPushManager.shared.setHeld(uuid: call.id, isOnHold: call.isOnHold)
    }

    func setAudioRoute(_ route: AudioRoute) {
        activeCall?.audioRoute = route
        CallKitAndPushManager.shared.setAudioRoute(route)
    }

    func sendDtmf(_ digit: String) {
        if keypadTonesEnabled {
            DtmfTonePlayer.playTone(for: digit)
        }
        guard activeCall != nil else { return }
        activeCall?.dtmfDigitsSent.append(digit)
        LinphoneSipBridge.shared.sendDtmfDigit(digit)
    }

    func playKeypadToneIfEnabled(for key: String) {
        if keypadTonesEnabled {
            DtmfTonePlayer.playTone(for: key)
        }
    }

    private func cleanupAfterCallEnded() {
        if let call = activeCall, let report = call.mediaSummary.report(call.telemetry) {
            RegistrationHistory.record(report)
        }
        transferTimeout?.cancel()
        transferTimeout = nil
        gatewayTimeout?.cancel()
        gatewayTimeout = nil
        gatewayWake = nil
        answerAfterInvite = false
        stopTelemetryTimer()
        pendingFallbackTarget = nil
        pendingFallbackDomain = nil
        hasAnsweredCurrentIncomingCall = false
        activeCall = nil
        if registrationRetry == nil, pendingHandoff || !registrationState.isRegistered { scheduleRecovery(after: 3) }
        dialInput = ""
    }

    // MARK: - Contacts & Recents

    func upsertContact(_ contact: LinkGoContact) {
        if let idx = contacts.firstIndex(where: { $0.id == contact.id }) {
            contacts[idx] = contact
        } else {
            contacts.append(contact)
        }
        saveState()
    }

    func addContact(name: String, number: String, note: String = "") {
        let trimmedName = name.trimmingCharacters(in: .whitespacesAndNewlines)
        let trimmedNumber = number.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmedName.isEmpty, !trimmedNumber.isEmpty else { return }
        let contact = LinkGoContact(
            name: trimmedName,
            number: trimmedNumber,
            note: note.trimmingCharacters(in: .whitespacesAndNewlines)
        )
        contacts.append(contact)
        saveState()
    }

    func toggleFavoriteContact(id: UUID) {
        guard let idx = contacts.firstIndex(where: { $0.id == id }) else { return }
        contacts[idx].isFavorite.toggle()
        saveState()
    }

    func deleteContact(id: UUID) {
        contacts.removeAll { $0.id == id }
        saveState()
    }

    func importDeviceContacts(_ entries: [DevicePhoneContactEntry], keepSynced: Bool) -> Int {
        var existingKeys = Set(contacts.map { DeviceContactImporter.canonicalPhoneKey($0.number) })
        var existingSyncKeys = Set(contacts.compactMap(\.deviceContactKey))
        var addedCount = 0

        for entry in entries {
            let key = entry.canonicalKey
            guard !key.isEmpty else { continue }
            if existingSyncKeys.contains(entry.syncKey) || existingKeys.contains(key) {
                continue
            }
            contacts.append(LinkGoContact(
                name: entry.name,
                number: entry.number,
                note: entry.label == "Phone" ? "Imported from Phone" : entry.label,
                isFavorite: false,
                deviceContactKey: entry.syncKey
            ))
            existingKeys.insert(key)
            existingSyncKeys.insert(entry.syncKey)
            addedCount += 1
        }

        if keepSynced {
            syncPhoneContactsEnabled = true
        }
        saveState()
        return addedCount
    }

    func syncPhoneContactsNow(silent: Bool = false) async {
        let granted = await DeviceContactImporter.requestAccess()
        guard granted else {
            if !silent {
                showBanner("Contacts access denied — enable in iOS Settings")
            }
            return
        }

        do {
            let deviceEntries = try await DeviceContactImporter.fetchDeviceContacts()
            var bySyncKey: [String: DevicePhoneContactEntry] = [:]
            for entry in deviceEntries {
                bySyncKey[entry.syncKey] = entry
            }
            var existingCanonical = Set(contacts.map { DeviceContactImporter.canonicalPhoneKey($0.number) })
            var updatedCount = 0
            var addedCount = 0

            // Update existing synced contacts if name/number changed
            for idx in contacts.indices {
                if let sKey = contacts[idx].deviceContactKey, let fresh = bySyncKey[sKey] {
                    if contacts[idx].name != fresh.name || contacts[idx].number != fresh.number {
                        contacts[idx].name = fresh.name
                        contacts[idx].number = fresh.number
                        updatedCount += 1
                    }
                }
            }

            // Add new phone contacts not already in LinkGo directory
            for entry in deviceEntries {
                if !existingCanonical.contains(entry.canonicalKey) {
                    contacts.append(LinkGoContact(
                        name: entry.name,
                        number: entry.number,
                        note: entry.label == "Phone" ? "Synced from Phone" : entry.label,
                        isFavorite: false,
                        deviceContactKey: entry.syncKey
                    ))
                    existingCanonical.insert(entry.canonicalKey)
                    addedCount += 1
                }
            }

            if addedCount > 0 || updatedCount > 0 {
                saveState()
            }
            if !silent {
                showBanner("Contacts synced: +\(addedCount) added, \(updatedCount) updated")
            }
        } catch {
            if !silent {
                showBanner("Contact sync failed: \(error.localizedDescription)")
            }
        }
    }

    func clearRecents() {
        recents.removeAll()
        saveState()
    }

    func deleteRecent(id: UUID) {
        recents.removeAll { $0.id == id }
        saveState()
    }

    func resolveContactName(for rawNumber: String) -> String? {
        let key = DeviceContactImporter.canonicalPhoneKey(rawNumber)
        guard !key.isEmpty else { return nil }
        return contacts.first { DeviceContactImporter.canonicalPhoneKey($0.number) == key }?.name
    }

    private func recordRecentCallIfNeeded(for call: ActiveCallSession, outcome: CallOutcome) {
        guard hasLoggedCurrentCallId != call.id else { return }
        hasLoggedCurrentCallId = call.id

        let duration = call.connectedTime.map { max(0, Int(Date().timeIntervalSince($0))) } ?? 0
        let direction: CallDirection = (call.direction == .inbound && outcome != .connected) ? .missed : call.direction
        let number = extractNumber(from: call.remoteUri)
        let recent = RecentCallItem(
            remoteNumber: number,
            displayName: call.remoteDisplayName,
            direction: direction,
            outcome: outcome,
            timestamp: call.startTime,
            durationSec: duration,
            codecUsed: call.codecName.isEmpty ? call.telemetry.codec : call.codecName
        )
        recents.insert(recent, at: 0)
        if recents.count > 200 {
            recents = Array(recents.prefix(200))
        }
        saveState()
    }

    private func extractNumber(from uri: String) -> String {
        let stripped = uri
            .replacingOccurrences(of: "sips:", with: "", options: [.caseInsensitive, .anchored])
            .replacingOccurrences(of: "sip:", with: "", options: [.caseInsensitive, .anchored])
        return stripped.split(separator: "@", maxSplits: 1).first.map(String.init) ?? uri
    }

    // MARK: - Diagnostic Capture (Real PCAP + Real WAV + NWPathMonitor + ZIP)

    func startDiagnosticCapture() {
        guard isVendorUnlocked else {
            showBanner("Unlock Vendor Mode to start diagnostics")
            return
        }
        guard !isDiagnosticCapturing, diagnosticManager.startSession() != nil else {
            showBanner("Couldn’t start diagnostic recording.")
            return
        }
        isDiagnosticCapturing = true
        diagnosticStats = diagnosticManager.currentStats()
        appendLog(.sys, "Diagnostic capture started (PCAP + Call WAV + Network + SIP trace)")

        // If a call is already active, start WAV recording immediately
        if let call = activeCall, call.state == .connected || call.state == .onHold {
            if let path = diagnosticManager.allocateCallRecordingFile()?.path {
                LinphoneSipBridge.shared.startRecordingActiveCall(to: path)
            }
        }

        startDiagnosticTimer()
        showBanner("Diagnostic capture recording...")
    }

    func discardDiagnosticBundle() {
        guard let bundle = pendingDiagnosticBundle else { return }
        pendingDiagnosticBundle = nil
        try? FileManager.default.removeItem(at: bundle.zipURL)
    }

    func stopDiagnosticCaptureAndPrepareEmail() {
        stopDiagnosticTimer()
        LinphoneSipBridge.shared.stopRecordingActiveCall()

        let accountSummary: String
        if let acc = activeAccount {
            accountSummary = """
            SIP Address: \(acc.sipAddress)
            Auth User: \(acc.effectiveAuthUser)
            Outbound Proxy: \(acc.outboundProxy.isEmpty ? "(none)" : acc.outboundProxy)
            Transport: \(acc.transport.rawValue):\(acc.port)
            Codec: \(acc.codecPreference.rawValue)
            STUN: \(acc.useStun ? acc.stunServer : (vendorSettings.stunEnabled ? vendorSettings.stunServer : "Disabled"))
            Register Interval: \(acc.registerIntervalSec)s
            Push Wake: \(acc.enablePushWake)
            Local SIP Port: \(vendorSettings.localSipPort)
            Dial Plan: \(dialPlanSettings.mode.label) (AreaCode=\(dialPlanSettings.normalizedAreaCode.isEmpty ? "none" : dialPlanSettings.normalizedAreaCode), Prefix=\(dialPlanSettings.normalizedPrefix.isEmpty ? "none" : dialPlanSettings.normalizedPrefix))
            """
        } else {
            accountSummary = "No active SIP account configured."
        }

        let bundle = diagnosticManager.stopAndBuildBundle(
            accountSummary: accountSummary,
            sipLogs: sipLogEntries,
            registrationStatus: registrationState.statusText,
            availabilityStatus: "\(callAvailabilityStatus.effectiveMode.label) — \(callAvailabilityStatus.headline)"
        )
        isDiagnosticCapturing = false
        diagnosticStats = DiagnosticCaptureStats()

        if let bundle = bundle {
            pendingDiagnosticBundle = bundle
            appendLog(.sys, "Diagnostic bundle created: \(bundle.filename) (\(bundle.fileSizeBytes) bytes, \(bundle.packetCount) packets, \(bundle.audioClipCount) WAV clips)")
        } else {
            showBanner("Failed to build diagnostic ZIP bundle")
        }
    }

    func clearSipLogs() {
        sipLogEntries.removeAll()
        appendLog(.sys, "SIP logs cleared")
    }

    func formattedSipLogsText() -> String {
        sipLogEntries.reversed().map(\.formattedLine).joined(separator: "\n")
    }

    // MARK: - CallKitVoipDelegate

    private var gatewayWake: String?
    private var answerAfterInvite = false
    private var gatewayTimeout: Task<Void, Never>?
    private var gatewayEnrollment: Task<Void, Never>?
    private var bindingRemoval: Task<Void, Never>?

    // Only detach this device. A new phone may already have taken over the line.
    private func removeDeviceBinding(_ account: SipAccountConfig) {
        gatewayEnrollment?.cancel()
        guard let line = account.managedLine, !voipPushToken.isEmpty,
              ManagedPairing(user: line, secret: account.password).valid,
              let bundle = Bundle.main.bundleIdentifier,
              let url = URL(string: "https://\(ManagedPairing.host)/v2/device") else { return }
        var request = URLRequest(url: url, timeoutInterval: 4)
        request.httpMethod = "POST"
        request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        request.setValue("Bearer " + account.password, forHTTPHeaderField: "Authorization")
        request.httpBody = try? JSONEncoder().encode(["line": line, "environment": ManagedPairing.environment,
            "topic": bundle + ".voip", "token": voipPushToken, "action": "remove"])
        let earlier = bindingRemoval
        bindingRemoval = Task {
            await earlier?.value
            let status = try? await GatewayNoRedirect.post(request, account: account)
            if status != 204 { RegistrationHistory.record("Managed device removal unconfirmed") }
        }
    }

    func acceptsPush(line: String?, nonce: String?) -> Bool {
        guard let account = activeAccount, account.acceptsWake(line: line, nonce: nonce) else { return false }
        guard account.managedLine != nil else { return true }
        return backgroundStandbyEnabled && registrationWanted && !unavailableCredentials.contains(account.id)
    }

    // Only explicitly provisioned gateway accounts may send a device token.
    private func enrollGatewayIfReady() {
        guard let account = activeAccount, account.linkGoGateway == true,
              registrationState.isRegistered else { return }
        guard account.enablePushWake, backgroundStandbyEnabled else {
            RegistrationHistory.record("Gateway push disabled")
            return
        }
        guard !voipPushToken.isEmpty else {
            RegistrationHistory.record("Gateway waiting for VoIP token")
            return
        }
        let path = account.managedLine == nil ? "/v1/device" : "/v2/device"
        guard let bundleID = Bundle.main.bundleIdentifier,
              AccountQrCodec.validGatewayPassword(account.password),
              account.domain.range(of: "^[A-Za-z0-9.-]+$", options: .regularExpression) != nil,
              let url = URL(string: "https://\(account.domain)\(path)") else {
            RegistrationHistory.record("Gateway account incomplete")
            return
        }
        var request = URLRequest(url: url, timeoutInterval: 5)
        request.httpMethod = "POST"
        request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        request.setValue("Bearer " + account.password, forHTTPHeaderField: "Authorization")
        var body = ["token": voipPushToken, "topic": bundleID + ".voip"]
        if let line = account.managedLine {
            body["line"] = line
            body["environment"] = ManagedPairing.environment
        }
        body["ready"] = gatewayWake
        request.httpBody = try? JSONEncoder().encode(body)
        let wake = gatewayWake
        let token = voipPushToken
        let removal = bindingRemoval
        gatewayEnrollment?.cancel()
        RegistrationHistory.record("Gateway enrollment queued")
        gatewayEnrollment = Task { [weak self] in
            if account.managedLine != nil && wake == nil { await removal?.value }
            for attempt in 0...2 {
                if attempt > 0 {
                    do { try await Task.sleep(for: .seconds(attempt == 1 ? 2 : 8)) } catch { return }
                }
                guard let self, !Task.isCancelled, self.registrationWanted,
                      self.registrationState.isRegistered, self.activeAccount == account,
                      self.backgroundStandbyEnabled, self.gatewayWake == wake, self.voipPushToken == token else { return }
                RegistrationHistory.record(wake == nil ? "Gateway enrollment requested" : "Gateway wake acknowledgment requested")
                do {
                    let status = try await GatewayNoRedirect.post(request, account: account)
                    guard !Task.isCancelled, self.activeAccount == account else { return }
                    RegistrationHistory.record("Gateway HTTP \(status)")
                    if status == 204 {
                        if self.gatewayWake == wake { self.gatewayWake = nil }
                        self.appendLog(.sys, wake == nil ? "Gateway device enrolled" : "Gateway wake acknowledged")
                        return
                    }
                    self.appendLog(.err, "Gateway enrollment returned HTTP \(status)")
                    guard wake == nil, [408, 500, 502, 503, 504].contains(status) else { return }
                } catch {
                    guard !Task.isCancelled, self.activeAccount == account else { return }
                    let code = (error as? URLError)?.code
                    RegistrationHistory.record("Gateway connection error \(code?.rawValue ?? 0)")
                    if let underlying = (error as NSError).userInfo[NSUnderlyingErrorKey] as? NSError {
                        RegistrationHistory.record("Gateway underlying error \(underlying.code)")
                    }
                    self.appendLog(.err, "Gateway enrollment failed. Check HTTPS connectivity.")
                    guard wake == nil, let code,
                          [.timedOut, .networkConnectionLost, .cannotConnectToHost, .notConnectedToInternet].contains(code)
                    else { return }
                }
            }
        }
    }

    nonisolated func didReceiveIncomingVoipPush(callUUID: UUID, payload: [AnyHashable: Any], completion: @escaping () -> Void) {
        let caller = (payload["caller"] as? String) ?? (payload["from"] as? String) ?? "Incoming Call"
        let payloadDisplayName = (payload["displayName"] as? String) ?? caller
        let gatewayNonce = payload["linkgo"] as? String
        let gatewayLine = payload["line"] as? String
        let malformedLine = payload["line"] != nil && gatewayLine == nil
        Task { @MainActor [weak self] in
            guard let self else { completion(); return }
            guard !malformedLine,
                  self.acceptsPush(line: gatewayLine, nonce: gatewayNonce) else {
                CallKitAndPushManager.shared.endCall(uuid: callUUID, isRemote: true, reason: .failed)
                completion()
                return
            }
            let displayName = self.resolveContactName(for: caller) ?? payloadDisplayName

            RegistrationHistory.record("VoIP push received")
            self.appendLog(.rx, "VoIP Push received for \(caller) (uuid=\(callUUID.uuidString.prefix(8)))")

            if let current = self.activeCall {
                if current.id != callUUID {
                    CallKitAndPushManager.shared.endCall(uuid: callUUID, isRemote: true, reason: .declinedElsewhere)
                }
                completion()
                return
            }
            if let nonce = gatewayNonce {
                guard self.backgroundStandbyEnabled, self.activeCall == nil else {
                    CallKitAndPushManager.shared.endCall(uuid: callUUID, isRemote: true, reason: .failed)
                    completion()
                    return
                }
                // The shared resume path issues one refresh before the gateway is acknowledged.
                self.gatewayWake = nonce
                self.gatewayTimeout?.cancel()
                self.gatewayTimeout = Task { @MainActor [weak self] in
                    do { try await Task.sleep(for: .seconds(16)) } catch { return }
                    guard let self, self.activeCall?.id == callUUID,
                          self.activeCall?.callId.isEmpty == true else { return }
                    CallKitAndPushManager.shared.endCall(uuid: callUUID, isRemote: true, reason: .failed)
                    self.cleanupAfterCallEnded()
                }
            }
            self.resumeRegistrationIfNeeded()

            // Prepare incoming call session using the exact CallKit UUID reported in pushRegistry
            if self.activeCall == nil {
                self.hasAnsweredCurrentIncomingCall = false
                self.hasLoggedCurrentCallId = nil
                self.activeCall = ActiveCallSession(
                    id: callUUID,
                    remoteUri: caller,
                    remoteDisplayName: displayName,
                    direction: .inbound,
                    state: .incoming,
                    startTime: Date(),
                    statusDetail: "Incoming via VoIP Push"
                )
            }
            completion()
        }
    }

    nonisolated func didUpdateVoipPushToken(_ tokenHex: String) {
        Task { @MainActor in
            self.voipPushToken = tokenHex
            RegistrationHistory.record("VoIP token updated")
            self.appendLog(.sys, "APNs VoIP push token updated")
            if self.activeAccount?.linkGoGateway == true {
                self.enrollGatewayIfReady()
            } else {
                LinphoneSipBridge.shared.updateVoipPushToken(tokenHex)
            }
        }
    }

    nonisolated func didAnswerCallFromSystem(uuid: UUID) {
        Task { @MainActor in
            guard self.activeCall?.id == uuid else { return }
            self.appendLog(.sys, "CallKit answered call \(uuid.uuidString.prefix(8))")
            self.performSipAnswerIfNeeded()
        }
    }

    nonisolated func didEndCallFromSystem(uuid: UUID) {
        Task { @MainActor in
            guard let call = self.activeCall, call.id == uuid else { return }
            self.appendLog(.sys, "CallKit ended call \(uuid.uuidString.prefix(8))")
            if call.state == .incoming {
                LinphoneSipBridge.shared.declineIncomingCall(leg: call.sipLeg)
                self.recordRecentCallIfNeeded(for: call, outcome: .declined)
            } else {
                let outcome: CallOutcome = call.connectedTime != nil ? .connected : .noAnswer
                LinphoneSipBridge.shared.hangupActiveCall(leg: call.sipLeg)
                self.recordRecentCallIfNeeded(for: call, outcome: outcome)
            }
            self.cleanupAfterCallEnded()
        }
    }

    nonisolated func didSetMuteFromSystem(uuid: UUID, isMuted: Bool) {
        Task { @MainActor in
            guard self.activeCall?.id == uuid else { return }
            self.activeCall?.isMuted = isMuted
            LinphoneSipBridge.shared.setMicrophoneMuted(isMuted)
        }
    }

    nonisolated func didSetHoldFromSystem(uuid: UUID, isOnHold: Bool) {
        Task { @MainActor in
            guard self.activeCall?.id == uuid else { return }
            self.activeCall?.isOnHold = isOnHold
            self.activeCall?.state = isOnHold ? .onHold : .connected
            LinphoneSipBridge.shared.setCallHeld(isOnHold)
        }
    }

    nonisolated func didSendDtmfFromSystem(uuid: UUID, digits: String) {
        Task { @MainActor in
            guard self.activeCall?.id == uuid else { return }
            for ch in digits {
                let s = String(ch)
                self.activeCall?.dtmfDigitsSent.append(s)
                LinphoneSipBridge.shared.sendDtmfDigit(s)
            }
        }
    }

    nonisolated func didChangeCellularCallState(isRinging: Bool, isConnected: Bool) {
        Task { @MainActor in
            guard var call = self.activeCall else { return }
            self.appendLog(.sys, "Cellular call state changed: ringing=\(isRinging), connected=\(isConnected) (policy=\(self.cellularCallPolicy.rawValue))")

            if isConnected {
                switch self.cellularCallPolicy {
                case .holdAndResume:
                    if !call.isOnHold && (call.state == .connected || call.state == .ringing) {
                        call.isOnHold = true
                        call.isPausedForCellular = true
                        call.state = .onHold
                        call.statusDetail = "Paused for Cellular Call"
                        self.activeCall = call
                        LinphoneSipBridge.shared.setCallHeld(true)
                        CallKitAndPushManager.shared.setHeld(uuid: call.id, isOnHold: true)
                    }
                case .endLinkGoCall:
                    self.appendLog(.sys, "Ending LinkGo call per Cellular Call Policy")
                    self.hangupCall()
                case .keepActive:
                    break
                }
            } else if !isRinging {
                // Cellular call ended or was declined
                if call.isPausedForCellular {
                    call.isPausedForCellular = false
                    call.isOnHold = false
                    call.state = .connected
                    call.statusDetail = "Resumed after Cellular Call"
                    self.activeCall = call
                    LinphoneSipBridge.shared.setCallHeld(false)
                    CallKitAndPushManager.shared.setHeld(uuid: call.id, isOnHold: false)
                    CallKitAndPushManager.shared.setAudioRoute(call.audioRoute)
                } else if self.cellularCallPolicy == .keepActive {
                    CallKitAndPushManager.shared.setAudioRoute(call.audioRoute)
                }
            }
        }
    }

    // MARK: - LinphoneSipBridgeDelegate

    private func registrationEnded(label: String, retry: Bool) {
        endRegistrationTask()
        lease = nil
        registrationState = .unregistered(accountLabel: label)
        guard retry, registrationWanted, !registrationBlocked, activeAccount?.linkGoGateway != true,
              registrationRetry == nil,
              let delay = RegistrationPolicy.retryDelay(status: 0, attempt: retryAttempt) else { return }
        retryAttempt += 1
        scheduleRecovery(after: delay)
    }

    nonisolated func didChangeRegistrationState(
        accountLabel: String,
        sipAddress: String,
        transport: SipTransportProtocol,
        grantedSeconds: Int?,
        responseCode status: Int,
        stateName: String,
        message: String
    ) {
        Task { @MainActor in
            guard self.registrationWanted, let account = self.activeAccount, account.sipAddress == sipAddress else { return }
            RegistrationHistory.record("Registration \(stateName), code \(status)")
            switch stateName {
            case "Progress", "Refreshing":
                self.registrationState = .registering(accountLabel: accountLabel)
            case "Ok":
                let lease = RegistrationLease(confirmedAt: Date(), granted: grantedSeconds,
                                              requested: max(30, account.registerIntervalSec))
                guard lease.isValid else {
                    RegistrationHistory.record("PBX returned zero registration lifetime")
                    self.registrationEnded(label: accountLabel, retry: true)
                    return
                }
                self.resetRecovery()
                self.lease = lease
                RegistrationHistory.record(lease.summary(at: Date()))
                self.registrationState = .registered(
                    accountLabel: accountLabel,
                    sipAddress: sipAddress,
                    expiresInSec: lease.duration,
                    transport: transport,
                    publicEndpoint: self.lastStunResult?.endpointString
                )
                if self.activeAccount?.sipAddress == sipAddress { self.enrollGatewayIfReady() }
            case "Cleared", "None":
                self.registrationEnded(label: accountLabel, retry: self.lease != nil)
            case "Failed":
                self.endRegistrationTask()
                self.lease = nil
                if let delay = RegistrationPolicy.retryDelay(status: status, attempt: self.retryAttempt) {
                    self.retryAttempt += 1
                    self.scheduleRecovery(after: delay)
                } else {
                    self.registrationBlocked = true
                    self.registrationRetry?.cancel()
                }
                self.registrationState = .error(accountLabel: accountLabel, message: message.isEmpty ? "Registration failed" : message)
            default:
                break
            }
        }
    }

    nonisolated func didRejectSecondCall(remoteUri: String, displayName: String) {
        Task { @MainActor in
            self.logStandaloneMissedCall(remoteUri: remoteUri, displayName: displayName, outcome: .declined)
        }
    }

    nonisolated func didReceiveIncomingCall(leg: UUID, callId: String, remoteUri: String, remoteDisplayName: String) {
        Task { @MainActor in
            if self.activeCall?.sipLeg == leg {
                if !callId.isEmpty { self.activeCall?.callId = callId }
                return
            }
            RegistrationHistory.record("Incoming SIP call delivered to app")
            self.refreshCallAvailabilityStatus()

            // 1. Auto-Busy during active regular cellular call
            if self.busyOnCellularCall && CallKitAndPushManager.shared.isExternalCellularCallActive {
                self.appendLog(.sys, "Incoming SIP call auto-busied (cellular call active)")
                LinphoneSipBridge.shared.declineIncomingCall(leg: leg)
                self.logStandaloneMissedCall(remoteUri: remoteUri, displayName: remoteDisplayName, outcome: .declined)
                return
            }

            // 2. Enforce Call Availability (DND / Send to Voicemail / Schedules)
            switch self.callAvailabilityStatus.effectiveMode {
            case .sendToVoicemail:
                self.appendLog(.sys, "Incoming SIP call sent to voicemail (486 Busy Here)")
                LinphoneSipBridge.shared.declineIncomingCall(leg: leg)
                self.logStandaloneMissedCall(remoteUri: remoteUri, displayName: remoteDisplayName, outcome: .declined)
                return

            case .appDnd:
                // App-only DND: leave SIP INVITE unanswered so desk phones & other registrations keep ringing!
                self.appendLog(.sys, "Incoming SIP call silenced by App-Only DND (desk phone still rings)")
                self.logStandaloneMissedCall(remoteUri: remoteUri, displayName: remoteDisplayName, outcome: .noAnswer)
                return

            case .acceptCalls:
                break
            }

            let number = self.extractNumber(from: remoteUri)
            let resolvedName = self.resolveContactName(for: number) ?? self.resolveContactName(for: remoteUri) ?? remoteDisplayName

            // If VoIP push already created an incoming CallKit session, enrich it with real SIP metadata
            if var existing = self.activeCall, existing.sipLeg == nil, existing.direction == .inbound, existing.state == .incoming {
                existing.sipLeg = leg
                existing.callId = callId
                existing.statusDetail = "Incoming SIP call"
                self.activeCall = existing
                self.gatewayTimeout?.cancel()
                self.gatewayTimeout = nil
                self.gatewayWake = nil
                if self.answerAfterInvite {
                    self.answerAfterInvite = false
                    self.performSipAnswerIfNeeded()
                }
                return
            }

            // If user is already on another LinkGo call, busy out the second call cleanly
            if self.activeCall != nil {
                LinphoneSipBridge.shared.declineIncomingCall(leg: leg)
                self.logStandaloneMissedCall(remoteUri: remoteUri, displayName: resolvedName, outcome: .declined)
                return
            }

            let callUUID = UUID()
            self.hasAnsweredCurrentIncomingCall = false
            self.hasLoggedCurrentCallId = nil
            self.activeCall = ActiveCallSession(
                id: callUUID,
                sipLeg: leg,
                callId: callId,
                remoteUri: remoteUri,
                remoteDisplayName: resolvedName,
                direction: .inbound,
                state: .incoming,
                startTime: Date(),
                statusDetail: "Incoming SIP call"
            )

            CallKitAndPushManager.shared.reportIncomingCall(
                uuid: callUUID,
                handle: number,
                displayName: resolvedName
            )
        }
    }

    nonisolated func didChangeCallState(
        leg: UUID,
        callId: String,
        stateName: String,
        message: String,
        statusCode: Int,
        codecName: String,
        isIncoming: Bool
    ) {
        Task { @MainActor in
            guard self.activeCall?.sipLeg == leg else { return }
            if !codecName.isEmpty {
                self.activeCall?.codecName = codecName
            }
            if !callId.isEmpty {
                self.activeCall?.callId = callId
            }

            switch stateName {
            case "OutgoingInit", "OutgoingProgress":
                self.activeCall?.state = .dialing
                self.activeCall?.statusDetail = message.isEmpty ? "Dialing..." : message
                if let uuid = self.activeCall?.id {
                    CallKitAndPushManager.shared.reportOutgoingCallConnecting(uuid: uuid)
                }

            case "OutgoingRinging", "OutgoingEarlyMedia":
                self.activeCall?.state = .ringing
                self.activeCall?.statusDetail = "Ringing..."

            case "Connected", "StreamsRunning":
                self.pendingFallbackTarget = nil
                self.activeCall?.state = .connected
                self.activeCall?.isOnHold = false
                if self.activeCall?.statusDetail != "Transfer failed" && self.activeCall?.statusDetail != "Transfer unconfirmed" {
                    self.activeCall?.statusDetail = codecName.isEmpty ? "Connected" : "Connected (\(codecName))"
                }
                if self.activeCall?.connectedTime == nil {
                    self.activeCall?.connectedTime = Date()
                    if let call = self.activeCall, call.direction == .outbound {
                        CallKitAndPushManager.shared.reportOutgoingCallConnected(uuid: call.id)
                    }
                }
                self.startTelemetryTimer()

            case "Paused", "Pausing", "PausedByRemote":
                self.activeCall?.state = .onHold
                self.activeCall?.isOnHold = true
                if stateName == "PausedByRemote" {
                    self.activeCall?.statusDetail = "Held by remote party"
                }

            case "Resuming":
                self.activeCall?.state = .connected
                self.activeCall?.isOnHold = false

            case "Referred":
                self.activeCall?.statusDetail = "Transfer requested"

            case "Error", "End", "Released":
                // Automatic Dial-Plan fallback retry on 404 / 484 / 604 if outbound call never connected
                if let call = self.activeCall,
                   call.direction == .outbound,
                   call.connectedTime == nil,
                   [404, 484, 604].contains(statusCode),
                   let fallback = self.pendingFallbackTarget,
                   let domain = self.pendingFallbackDomain {
                    self.pendingFallbackTarget = nil
                    self.appendLog(.sys, "SIP \(statusCode) received — retrying outbound call with alternate dial-plan format: \(fallback)")
                    self.activeCall?.statusDetail = "Retrying as \(fallback)..."
                    let recordPath = self.isDiagnosticCapturing
                        ? self.diagnosticManager.allocateCallRecordingFile()?.path
                        : nil
                    let started = LinphoneSipBridge.shared.startCall(
                        dialedTarget: fallback,
                        domain: domain,
                        transport: self.pendingFallbackTransport,
                        port: self.pendingFallbackPort,
                        recordFilePath: recordPath
                    )
                    if started, let next = LinphoneSipBridge.shared.currentLeg {
                        self.activeCall?.sipLeg = next
                        self.activeCall?.callId = ""
                        return
                    }
                }

                guard let call = self.activeCall else { return }
                let failure = call.outgoingFailureMessage(status: statusCode, isError: stateName == "Error")
                let outcome: CallOutcome
                if call.connectedTime != nil {
                    outcome = .connected
                } else if [486, 600, 603].contains(statusCode) {
                    outcome = .declined
                } else {
                    outcome = failure != nil || stateName == "Error" ? .failed : .noAnswer
                }
                let endReason: CXCallEndedReason
                if stateName == "Error" || failure != nil {
                    endReason = .failed
                } else {
                    endReason = call.direction == .inbound && call.connectedTime == nil ? .unanswered : .remoteEnded
                }
                self.recordRecentCallIfNeeded(for: call, outcome: outcome)
                CallKitAndPushManager.shared.endCall(uuid: call.id, isRemote: true, reason: endReason)
                self.cleanupAfterCallEnded()
                if let failure { self.showBanner(failure) }

            default:
                break
            }
        }
    }

    nonisolated func didCaptureSipFrame(
        isOutgoing: Bool,
        rawMessage: String,
        summary: String,
        remoteHost: String,
        remotePort: Int
    ) {
        Task { @MainActor in
            let dir: SipLogDirection = isOutgoing ? .tx : .rx
            self.appendLog(dir, summary, detail: rawMessage)
            if self.isDiagnosticCapturing {
                let transport = self.activeAccount?.transport ?? .udp
                self.diagnosticManager.recordSipPacket(
                    rawMessage: rawMessage,
                    isOutgoing: isOutgoing,
                    transport: transport,
                    remoteHost: remoteHost,
                    remotePort: remotePort,
                    localPort: self.vendorSettings.localSipPort
                )
            }
        }
    }

    nonisolated func didEmitBridgeLog(direction: SipLogDirection, summary: String, detail: String) {
        Task { @MainActor in
            self.appendLog(direction, summary, detail: detail)
        }
    }

    private func logStandaloneMissedCall(remoteUri: String, displayName: String, outcome: CallOutcome) {
        let number = extractNumber(from: remoteUri)
        let resolvedName = resolveContactName(for: number) ?? displayName
        let item = RecentCallItem(
            remoteNumber: number,
            displayName: resolvedName,
            direction: .missed,
            outcome: outcome,
            timestamp: Date(),
            durationSec: 0
        )
        recents.insert(item, at: 0)
        if recents.count > 200 {
            recents = Array(recents.prefix(200))
        }
        saveState()
    }

    // MARK: - Timers (Swift Concurrency)

    private func startAvailabilityTimer() {
        availabilityTask?.cancel()
        availabilityTask = Task { [weak self] in
            while !Task.isCancelled {
                try? await Task.sleep(for: .seconds(15))
                guard !Task.isCancelled else { break }
                self?.refreshCallAvailabilityStatus()
                self?.checkRegistrationDeadline()
            }
        }
    }

    private func startTelemetryTimer() {
        telemetryTask?.cancel()
        telemetryTask = Task { [weak self] in
            while !Task.isCancelled {
                try? await Task.sleep(for: .seconds(1))
                guard !Task.isCancelled, let self = self, var call = self.activeCall else { break }
                if let stats = LinphoneSipBridge.shared.currentTelemetry() {
                    call.telemetry = stats
                    if call.state == .connected && !call.isOnHold {
                        call.mediaSummary.sample(stats, output: CallKitAndPushManager.shared.actualOutput())
                    }
                    if !stats.codec.isEmpty {
                        call.codecName = stats.codec
                    }
                    self.activeCall = call
                }
            }
        }
    }

    private func stopTelemetryTimer() {
        telemetryTask?.cancel()
        telemetryTask = nil
    }

    private func startDiagnosticTimer() {
        diagnosticTask?.cancel()
        diagnosticTask = Task { [weak self] in
            while !Task.isCancelled {
                try? await Task.sleep(for: .seconds(1))
                guard !Task.isCancelled, let self = self, self.isDiagnosticCapturing else { break }
                self.diagnosticStats = self.diagnosticManager.currentStats()
            }
        }
    }

    private func stopDiagnosticTimer() {
        diagnosticTask?.cancel()
        diagnosticTask = nil
    }

    // MARK: - Logging & Banner Helpers

    func appendLog(_ direction: SipLogDirection, _ summary: String, detail: String = "") {
        let entry = SipLogEntry(direction: direction, summary: summary, detail: detail)
        sipLogEntries.insert(entry, at: 0)
        if sipLogEntries.count > 400 {
            sipLogEntries.removeLast(sipLogEntries.count - 400)
        }
        if isDiagnosticCapturing {
            diagnosticManager.recordEvent("[\(direction.rawValue)] \(summary)", isError: direction == .err)
        }
    }

    private var bannerDismissal: Task<Void, Never>?

    func showBanner(_ text: String) {
        bannerDismissal?.cancel()
        bannerMessage = text
        bannerDismissal = Task { [weak self] in
            do { try await Task.sleep(for: .seconds(3.5)) } catch { return }
            self?.bannerMessage = nil
        }
    }

    // MARK: - Persistence (Keychain for SIP Passwords + UserDefaults for Settings)

    private func saveState() {
        let encoder = JSONEncoder()

        if let data = try? encoder.encode(recents) { defaults.set(data, forKey: StorageKey.recents) }
        if let data = try? encoder.encode(contacts) { defaults.set(data, forKey: StorageKey.contacts) }
        if let data = try? encoder.encode(dialPlanSettings) { defaults.set(data, forKey: DialPlanSettings.storageKey) }
        if let data = try? encoder.encode(vendorSettings) { defaults.set(data, forKey: StorageKey.vendor) }
        if let data = try? encoder.encode(callAvailabilitySettings) { defaults.set(data, forKey: StorageKey.availability) }

        defaults.set(themeMode.rawValue, forKey: StorageKey.theme)
        defaults.set(cellularCallPolicy.rawValue, forKey: StorageKey.cellularPolicy)
        defaults.set(busyOnCellularCall, forKey: StorageKey.busyOnCell)
        defaults.set(keypadTonesEnabled, forKey: StorageKey.keypadTones)
        defaults.set(backgroundStandbyEnabled, forKey: StorageKey.backgroundStandby)
        defaults.set(showTroubleshootingInfo, forKey: StorageKey.troubleshooting)
        defaults.set(syncPhoneContactsEnabled, forKey: StorageKey.syncContacts)
        defaults.set(lastDialedNumber, forKey: StorageKey.lastDialed)
    }

    private func loadState() {
        let decoder = JSONDecoder()

        readAccounts()

        if let data = defaults.data(forKey: StorageKey.recents),
           let decoded = try? decoder.decode([RecentCallItem].self, from: data) {
            recents = decoded
        }
        if let data = defaults.data(forKey: StorageKey.contacts),
           let decoded = try? decoder.decode([LinkGoContact].self, from: data) {
            contacts = decoded
        }
        dialPlanSettings = DialPlanSettings.load(from: defaults)
        if let data = defaults.data(forKey: StorageKey.vendor),
           let decoded = try? decoder.decode(VendorNetworkSettings.self, from: data) {
            vendorSettings = decoded
        }
        if let data = defaults.data(forKey: StorageKey.availability),
           let decoded = try? decoder.decode(CallAvailabilitySettings.self, from: data) {
            callAvailabilitySettings = decoded
        }
        if let rawTheme = defaults.string(forKey: StorageKey.theme),
           let mode = AppThemeMode(rawValue: rawTheme) {
            themeMode = mode
        }
        if let rawPolicy = defaults.string(forKey: StorageKey.cellularPolicy),
           let policy = CellularCallPolicy(rawValue: rawPolicy) {
            cellularCallPolicy = policy
        }
        if defaults.object(forKey: StorageKey.busyOnCell) != nil {
            busyOnCellularCall = defaults.bool(forKey: StorageKey.busyOnCell)
        }
        if defaults.object(forKey: StorageKey.keypadTones) != nil {
            keypadTonesEnabled = defaults.bool(forKey: StorageKey.keypadTones)
        }
        if defaults.object(forKey: StorageKey.backgroundStandby) != nil {
            backgroundStandbyEnabled = defaults.bool(forKey: StorageKey.backgroundStandby)
        }
        if defaults.object(forKey: StorageKey.troubleshooting) != nil {
            showTroubleshootingInfo = defaults.bool(forKey: StorageKey.troubleshooting)
        }
        if defaults.object(forKey: StorageKey.syncContacts) != nil {
            syncPhoneContactsEnabled = defaults.bool(forKey: StorageKey.syncContacts)
        }
        lastDialedNumber = defaults.string(forKey: StorageKey.lastDialed) ?? ""

    }
}

private final class GatewayNoRedirect: NSObject, URLSessionTaskDelegate {
    @MainActor
    static func post(_ request: URLRequest, account: SipAccountConfig) async throws -> Int {
#if DEBUG
        if account.domain == MobilePilot.host && account.managedLine == nil {
            guard MobilePilot.accepts(account), account.username == "362", let body = request.httpBody else {
                throw URLError(.badURL)
            }
            return try await PilotEnrollment.post(password: account.password, body: body)
        }
#endif
        return try await send(request).1
    }

    @MainActor
    static func send(_ request: URLRequest) async throws -> (Data, Int) {
        let session = await Task.detached(priority: .userInitiated) {
            URLSession(configuration: .ephemeral, delegate: GatewayNoRedirect(), delegateQueue: nil)
        }.value
        defer { session.invalidateAndCancel() }
        let (data, response) = try await session.data(for: request)
        return (data, (response as? HTTPURLResponse)?.statusCode ?? 0)
    }

    nonisolated func urlSession(_ session: URLSession, task: URLSessionTask,
        willPerformHTTPRedirection response: HTTPURLResponse, newRequest request: URLRequest,
        completionHandler: @escaping @Sendable (URLRequest?) -> Void) {
        completionHandler(nil)
    }
}
