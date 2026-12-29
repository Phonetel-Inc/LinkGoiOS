import SwiftUI
import AVFoundation
import PhotosUI
import UIKit

private struct CustomerServiceNotice: View {
    var body: some View {
        Label("Link*Go* Voice calling requires an active Link Solutions customer account.",
              systemImage: "info.circle")
            .font(.subheadline)
            .fixedSize(horizontal: false, vertical: true)
            .accessibilityIdentifier("linkgo.customerRequirement")
    }
}

struct AccountsSettingsView: View {
    @EnvironmentObject var appState: LinkGoViewModel

    private struct EditorSession: Identifiable {
        let id = UUID()
        let account: SipAccountConfig?
    }

    @State private var editorSession: EditorSession?
    @AppStorage("linkgo_show_managed_setup") private var managedByDefault = true
    @State private var sharingAccount: SipAccountConfig? = nil
    @State private var showQrScanner = false
    @State private var vendorCodeInput = ""
    @State private var vendorError: String? = nil
    @State private var confirmDiagnosticRecording = false

    var body: some View {
        NavigationStack {
            Form {
                // Live Line Status + Quick DND / Other Options
                Section {
                    RegistrationStatusBar()
                        .listRowInsets(EdgeInsets())
                        .listRowBackground(Color.clear)
                }

                // SIP Accounts
                Section("SIP Accounts") {
                    CustomerServiceNotice()
                    if appState.accountLoadFailed || !appState.unavailableCredentials.isEmpty {
                        Label(appState.accountLoadFailed
                            ? "Couldn’t load saved accounts. Your saved data has been kept."
                            : "Some passwords are unavailable. Unlock the iPhone and retry, or edit the affected account to re-enter its password.",
                            systemImage: "exclamationmark.triangle")
                        Button("Retry Loading Accounts") { appState.retryAccountLoad() }
                    }
                    if appState.accounts.isEmpty && !appState.accountLoadFailed {
                        Text("Add your account credentials or scan a QR code to connect and make calls.")
                            .font(.subheadline)
                            .foregroundStyle(.secondary)
                    } else {
                        ForEach(appState.accounts) { account in
                            accountRow(account)
                        }
                    }

                    Button {
                        showQrScanner = true
                    } label: {
                        Label("Scan or Import QR Code", systemImage: "qrcode.viewfinder")
                            .foregroundStyle(Color("LinkPrimary"))
                    }

                    Button {
                        editorSession = EditorSession(account: nil)
                    } label: {
                        Label(managedByDefault ? "Enter PBX Details Manually" : "Add SIP Account Manually", systemImage: "plus.circle.fill")
                            .foregroundStyle(Color("LinkPrimary"))
                    }
                }

                // Call Availability (DND / Send to Voicemail / Schedules)
                Section("Call Availability & Schedules") {
                    let status = appState.callAvailabilityStatus
                    VStack(alignment: .leading, spacing: 4) {
                        Text(status.headline)
                            .font(.subheadline.weight(.semibold))
                            .foregroundStyle(availabilityColor(status.effectiveMode))
                        Text(status.detail)
                            .font(.caption)
                            .foregroundStyle(.secondary)
                    }

                    Toggle(isOn: Binding(
                        get: { appState.callAvailabilitySettings.manualDndEnabled },
                        set: { appState.setManualDnd($0) }
                    )) {
                        Text("App-Only Do Not Disturb")
                    }
                    .tint(Color("LinkTertiary"))

                    Button {
                        appState.showCallAvailabilitySheet = true
                    } label: {
                        Label("Manage DND, Voicemail & Schedules", systemImage: "calendar.badge.clock")
                            .foregroundStyle(Color("LinkPrimary"))
                    }
                }

                // Call Handling
                Section("Call Handling") {
                    Picker("When Cellular Call Arrives", selection: $appState.cellularCallPolicy) {
                        ForEach(CellularCallPolicy.allCases) { policy in
                            Text(policy.label).tag(policy)
                        }
                    }
                    Text(appState.cellularCallPolicy.description)
                        .font(.caption)
                        .foregroundStyle(.secondary)

                    Toggle(isOn: $appState.busyOnCellularCall) {
                        VStack(alignment: .leading, spacing: 2) {
                            Text("Auto-Busy Link*Go* During Cell Calls")
                            Text("Immediately reply 486 Busy Here to incoming Link*Go* calls while you are on a regular cellular call.")
                                .font(.caption)
                                .foregroundStyle(.secondary)
                        }
                    }
                    .tint(Color("LinkPrimary"))

                    if appState.isVendorUnlocked {
                        Toggle("Background Standby", isOn: $appState.backgroundStandbyEnabled)
                            .tint(Color("LinkPrimary"))
                    }
                }

                // Appearance
                Section("Appearance") {
                    Picker("Theme", selection: $appState.themeMode) {
                        ForEach(AppThemeMode.allCases) { mode in
                            Text(mode.rawValue).tag(mode)
                        }
                    }
                    .pickerStyle(.segmented)
                }

                Section("About Link*Go* Voice") {
                    NavigationLink {
                        LinkGoPrivacyView()
                    } label: {
                        Label("Privacy Policy & Support", systemImage: "hand.raised")
                    }
                    NavigationLink {
                        LinkGoLicenseView()
                    } label: {
                        Label("Source Code & Licenses", systemImage: "chevron.left.forwardslash.chevron.right")
                    }
                    if let version = Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String,
                       let build = Bundle.main.object(forInfoDictionaryKey: "CFBundleVersion") as? String {
                        LabeledContent("Version", value: "\(version) (\(build))")
                    }
                }

                Section("Vendor Mode (ConnectedLink Support)") {
                    if !appState.isVendorUnlocked {
                        HStack {
                            SecureField("Enter Vendor Passcode", text: $vendorCodeInput)
                                .keyboardType(.numberPad)
                            Button("Unlock") {
                                if appState.unlockVendorMode(with: vendorCodeInput) {
                                    vendorCodeInput = ""
                                    vendorError = nil
                                } else {
                                    vendorError = "Invalid Vendor Code"
                                }
                            }
                            .buttonStyle(.borderedProminent)
                            .tint(Color("LinkPrimary"))
                        }
                        if let error = vendorError {
                            Text(error)
                                .font(.caption)
                                .foregroundStyle(.red)
                        }
                    } else {
                        vendorUnlockedControls
                    }
                }
            }
            .navigationTitle("Accounts & Settings")
            .alert("Record calls for support?", isPresented: $confirmDiagnosticRecording) {
                Button("Cancel", role: .cancel) {}
                Button("Start Recording", role: .destructive) {
                    appState.startDiagnosticCapture()
                }
            } message: {
                Text("This records call audio, phone numbers, network details and call logs until you stop capture. Get permission from everyone on the call first. You choose whether to share the report.")
            }
            .sheet(item: $editorSession) { session in
                if session.account?.managedLine != nil || (session.account == nil && managedByDefault) {
                    ManagedSetupView(existing: session.account)
                } else {
                    AccountEditorView(
                        existing: session.account,
                        onRequestQrImport: {
                            editorSession = nil
                            DispatchQueue.main.asyncAfter(deadline: .now() + 0.35) {
                                showQrScanner = true
                            }
                        }
                    ) { saved in
                        appState.saveAccount(saved)
                    }
                }
            }
            .sheet(item: $sharingAccount) { acc in
                QrShareSheetView(account: acc)
            }
            .sheet(isPresented: $showQrScanner) {
                QrScannerSheetView()
            }
        }
    }

    // MARK: - Account Row

    private func accountRow(_ account: SipAccountConfig) -> some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack {
                VStack(alignment: .leading, spacing: 2) {
                    HStack(spacing: 6) {
                        Text(account.displayName(vendor: appState.isVendorUnlocked))
                            .font(.headline)
                        if account.isActive {
                            Text("ACTIVE")
                                .font(.caption2.weight(.heavy))
                                .padding(.horizontal, 6)
                                .padding(.vertical, 2)
                                .background(Color("StatusReadyGreen").opacity(0.18))
                                .foregroundStyle(Color("StatusReadyGreen"))
                                .clipShape(Capsule())
                        }
                    }
                    if appState.unavailableCredentials.contains(account.id) {
                        Text("Password unavailable").font(.caption).foregroundStyle(.red)
                    }
                    Text(account.displayDetails(vendor: appState.isVendorUnlocked))
                        .font(.caption)
                        .foregroundStyle(.secondary)
                    if account.managedLine != nil { Text("Managed").font(.caption) }
                }
                Spacer()
                Button {
                    sharingAccount = account
                } label: {
                    Image(systemName: "qrcode")
                        .font(.title3)
                        .foregroundStyle(Color("LinkPrimary"))
                }
                .buttonStyle(.plain)
            }

            if appState.isVendorUnlocked && appState.showTroubleshootingInfo {
                HStack(spacing: 6) {
                    infoChip(account.codecPreference.rawValue)
                    infoChip("\(account.registerIntervalSec)s")
                    if account.useStun {
                        infoChip("STUN")
                    }
                    if !account.outboundProxy.isEmpty {
                        infoChip("Proxy")
                    }
                }
            }

            HStack(spacing: 8) {
                if !account.isActive {
                    Button("Activate") {
                        appState.setActiveAccount(account)
                    }
                    .font(.caption.weight(.semibold))
                    .buttonStyle(.borderedProminent)
                    .tint(Color("LinkPrimary"))
                } else if appState.registrationState.isRegistered {
                    Button("Unregister") {
                        appState.unregisterActiveAccount()
                    }
                    .font(.caption.weight(.semibold))
                    .buttonStyle(.bordered)
                } else {
                    Button("Register") {
                        appState.registerActiveAccount()
                    }
                    .font(.caption.weight(.semibold))
                    .buttonStyle(.borderedProminent)
                    .tint(Color("StatusReadyGreen"))
                }

                Button("Edit") {
                    editorSession = EditorSession(account: account)
                }
                .font(.caption.weight(.semibold))
                .buttonStyle(.bordered)

                if appState.isVendorUnlocked {
                    Spacer()
                    Button(role: .destructive) {
                        appState.deleteAccount(account)
                    } label: {
                        Image(systemName: "trash")
                            .font(.caption)
                    }
                    .buttonStyle(.bordered)
                }
            }
        }
        .padding(.vertical, 4)
    }

    private func infoChip(_ text: String) -> some View {
        Text(text)
            .font(.caption2.weight(.bold))
            .padding(.horizontal, 7)
            .padding(.vertical, 2)
            .background(Color(.tertiarySystemFill))
            .foregroundStyle(.secondary)
            .clipShape(Capsule())
    }

    // MARK: - Vendor Mode Unlocked Controls

    @ViewBuilder
    private var vendorUnlockedControls: some View {
        Toggle("Use Managed PBX by Default", isOn: $managedByDefault)
        Text("Turn this off for direct SIP setup. Saved accounts keep their current registration method.")
            .font(.caption)
            .foregroundStyle(.secondary)
        NavigationLink {
            RegistrationHistoryView()
        } label: {
            Label("Registration History", systemImage: "clock.arrow.circlepath")
        }
        // Diagnostics & Capture
        Button {
            if appState.isDiagnosticCapturing {
                appState.stopDiagnosticCaptureAndPrepareEmail()
            } else {
                confirmDiagnosticRecording = true
            }
        } label: {
            Label(
                appState.isDiagnosticCapturing
                    ? "Stop & Email Support (\(DiagnosticCaptureManager.supportEmail))"
                    : "Start Support Diagnostic Capture",
                systemImage: appState.isDiagnosticCapturing ? "stop.circle.fill" : "record.circle"
            )
            .foregroundStyle(appState.isDiagnosticCapturing ? .red : Color("LinkTertiary"))
            .fontWeight(.semibold)
        }

        if appState.isDiagnosticCapturing {
            let stats = appState.diagnosticStats
            Text("Live Capture: \(stats.packetCount) SIP packets · \(stats.audioClipCount) WAV clips · \(stats.errorCount) errors · \(stats.networkEventCount) network events")
                .font(.caption.monospacedDigit())
                .foregroundStyle(.red)
        }

        Toggle("Show TX/RX & SIP Troubleshooting Info", isOn: $appState.showTroubleshootingInfo)
            .tint(Color("LinkPrimary"))

        Toggle("Keypad DTMF Touch Tones", isOn: $appState.keypadTonesEnabled)
            .tint(Color("LinkPrimary"))

        NavigationLink {
            SipLogsView()
        } label: {
            Label("SIP Trace Logs (\(appState.sipLogEntries.count))", systemImage: "doc.text.magnifyingglass")
        }

        // Dial Plan
        Picker("Dial Plan Mode", selection: $appState.dialPlanSettings.mode) {
            ForEach(DialPlanMode.allCases) { mode in
                Text(mode.label).tag(mode)
            }
        }

        HStack {
            Text("Default Area Code (7-digit)")
            Spacer()
            TextField("e.g. 303", text: $appState.dialPlanSettings.defaultAreaCode)
                .keyboardType(.numberPad)
                .multilineTextAlignment(.trailing)
                .frame(width: 90)
        }

        HStack {
            Text("Outbound Prefix")
            Spacer()
            TextField("Optional (e.g. 9)", text: $appState.dialPlanSettings.outboundPrefix)
                .keyboardType(.phonePad)
                .multilineTextAlignment(.trailing)
                .frame(width: 90)
        }

        Toggle("Bypass for Short Extensions", isOn: $appState.dialPlanSettings.allowShortExtensions)
            .tint(Color("LinkPrimary"))

        if appState.dialPlanSettings.allowShortExtensions {
            Stepper(
                "Max Extension Length: \(appState.dialPlanSettings.maxExtensionLength) digits",
                value: $appState.dialPlanSettings.maxExtensionLength,
                in: 2...7
            )
        }

        let sampleResult = DialPlanProcessor.resolve("303-555-1234", settings: appState.dialPlanSettings)
        Text("Preview: 303-555-1234 → \(sampleResult.resolvedTarget) (\(sampleResult.appliedRuleLabel))")
            .font(.caption.monospaced())
            .foregroundStyle(Color("LinkPrimary"))

        // Network, STUN & Timeouts
        Stepper("Local SIP Port: \(appState.vendorSettings.localSipPort)", value: $appState.vendorSettings.localSipPort, in: 1024...65000)
        Stepper("Keep-Alive Interval: \(appState.vendorSettings.keepAliveIntervalSec)s", value: $appState.vendorSettings.keepAliveIntervalSec, in: 10...120, step: 5)
        Stepper("Register Timeout: \(appState.vendorSettings.registerTimeoutSec)s", value: $appState.vendorSettings.registerTimeoutSec, in: 3...30)
        Stepper("Call Ring Timeout: \(appState.vendorSettings.callTimeoutSec)s", value: $appState.vendorSettings.callTimeoutSec, in: 15...120, step: 5)

        Toggle("Enable Global STUN NAT Traversal", isOn: $appState.vendorSettings.stunEnabled)
            .tint(Color("LinkPrimary"))

        HStack {
            TextField("STUN Server (host:port)", text: $appState.vendorSettings.stunServer)
                .textInputAutocapitalization(.never)
                .autocorrectionDisabled()
            Button {
                appState.testStunServer()
            } label: {
                if appState.isTestingStun {
                    ProgressView().controlSize(.small)
                } else {
                    Text("Test STUN")
                }
            }
            .buttonStyle(.bordered)
            .disabled(appState.isTestingStun)
        }

        if let stun = appState.lastStunResult {
            Label("Mapped NAT: \(stun.endpointString) (\(stun.latencyMs)ms)", systemImage: "checkmark.shield.fill")
                .font(.caption.monospaced())
                .foregroundStyle(Color("StatusReadyGreen"))
        } else if let err = appState.lastStunError {
            Label(err, systemImage: "exclamationmark.triangle.fill")
                .font(.caption)
                .foregroundStyle(.red)
        }

        Button {
            appState.applyVendorNetworkSettings()
        } label: {
            Label("Apply Network Settings & Reconnect", systemImage: "checkmark.circle.fill")
                .foregroundStyle(Color("LinkPrimary"))
        }

        Button {
            appState.wakeAndReregister()
        } label: {
            Label("Wake & Re-Register SIP Line", systemImage: "bolt.horizontal.circle")
        }

        // APNs VoIP Token
        if !appState.voipPushToken.isEmpty {
            HStack {
                VStack(alignment: .leading, spacing: 2) {
                    Text("APNs VoIP Token")
                        .font(.caption.weight(.semibold))
                    Text(String(appState.voipPushToken.prefix(28)) + "...")
                        .font(.caption2.monospaced())
                        .foregroundStyle(.secondary)
                }
                Spacer()
                Button("Copy") {
                    UIPasteboard.general.string = appState.voipPushToken
                    appState.showBanner("Copied VoIP push token")
                }
                .font(.caption)
                .buttonStyle(.bordered)
            }
        }

        Button("Lock Vendor Mode", role: .destructive) {
            appState.lockVendorMode()
        }
    }

    private func availabilityColor(_ mode: CallHandlingMode) -> Color {
        switch mode {
        case .acceptCalls: return Color("StatusReadyGreen")
        case .appDnd: return Color("LinkTertiary")
        case .sendToVoicemail: return .red
        }
    }
}

// MARK: - Account Editor

struct AccountEditorView: View {
    let existing: SipAccountConfig?
    let requiresPassword: Bool
    @EnvironmentObject private var appState: LinkGoViewModel
    let onRequestQrImport: (() -> Void)?
    let onSave: (SipAccountConfig) -> String?

    @Environment(\.dismiss) private var dismiss

    @State private var saveError: String?
    @State private var selectedPresetId: String = "custom"
    @State private var showPassword = false
    @State private var draft: SipAccountConfig
    @State private var portText: String
    @State private var linkGoGateway: Bool

    init(existing: SipAccountConfig?, requiresPassword: Bool = false,
         onRequestQrImport: (() -> Void)? = nil, onSave: @escaping (SipAccountConfig) -> String?) {
        self.existing = existing
        self.requiresPassword = requiresPassword
        self.onRequestQrImport = onRequestQrImport
        self.onSave = onSave
        let initial = existing ?? SipAccountConfig.newAccount()
        self.draft = initial
        self.portText = String(initial.port)
        self.linkGoGateway = initial.linkGoGateway == true
    }

    var body: some View {
        NavigationStack {
            Form {
                if existing == nil || requiresPassword {
                    CustomerServiceNotice()
                }
                if existing == nil, let onRequestQrImport {
                    Section {
                        Button {
                            onRequestQrImport()
                        } label: {
                            Label("Scan or Import Provisioning QR Instead", systemImage: "qrcode.viewfinder")
                                .foregroundStyle(Color("LinkPrimary"))
                        }

                        if appState.isVendorUnlocked {
                            Picker("Provider Preset", selection: $selectedPresetId) {
                                ForEach(SipProviderPreset.allPresets) { preset in
                                    Text(preset.name).tag(preset.id)
                                }
                            }
                            .onChange(of: selectedPresetId) { _, newId in
                                guard let preset = SipProviderPreset.allPresets.first(where: { $0.id == newId }) else { return }
                                if !preset.domain.isEmpty || preset == .panasonicNS { draft.domain = preset.domain }
                                draft.enablePushWake = preset.enablePushWake
                                if preset == .panasonicNS { linkGoGateway = false }
                                draft.outboundProxy = preset.outboundProxy
                                draft.transport = preset.transport
                                portText = String(preset.port)
                                draft.useStun = preset.useStun
                                draft.stunServer = preset.stunServer
                                draft.registerIntervalSec = preset.registerIntervalSec
                                if draft.label.isEmpty && preset.id != "custom" {
                                    draft.label = preset.name
                                }
                            }
                        }
                    }
                }

                Section("Account Identity") {
                    if requiresPassword {
                        Text(linkGoGateway
                             ? "Enter the 48-character gateway password from your installer and tap Save to connect."
                             : "This account was shared without a password. Enter the SIP password and tap Save to connect.")
                            .font(.footnote)
                    }
                    TextField("Account Label (e.g. Office Line)", text: $draft.label)
                    TextField("SIP Username / Extension", text: $draft.username)
                        .textInputAutocapitalization(.never)
                        .autocorrectionDisabled()
                    TextField("Auth Username (Optional)", text: $draft.authUsername)
                        .textInputAutocapitalization(.never)
                        .autocorrectionDisabled()
                    HStack {
                        if showPassword {
                            TextField("SIP Password", text: $draft.password)
                                .textInputAutocapitalization(.never)
                                .autocorrectionDisabled()
                        } else {
                            SecureField("SIP Password", text: $draft.password)
                        }
                        Button {
                            showPassword.toggle()
                        } label: {
                            Image(systemName: showPassword ? "eye.slash" : "eye")
                                .foregroundStyle(.secondary)
                        }
                        .buttonStyle(.plain)
                    }
                }

                Section(appState.isVendorUnlocked ? "Server & Transport" : "Server") {
                    TextField("SIP Domain / PBX Host", text: $draft.domain)
                        .textInputAutocapitalization(.never)
                        .autocorrectionDisabled()
                    if appState.isVendorUnlocked {
                        TextField("Outbound Proxy (Optional)", text: $draft.outboundProxy)
                            .textInputAutocapitalization(.never)
                            .autocorrectionDisabled()
                        Picker("Transport", selection: $draft.transport) {
                            ForEach(SipTransportProtocol.allCases) { proto in
                                Text(proto.rawValue).tag(proto)
                            }
                        }
                        .onChange(of: draft.transport) { _, newProto in
                            if portText == "5060" || portText == "5061" {
                                portText = String(newProto.defaultPort)
                            }
                        }
                    }
                    TextField("Port", text: $portText)
                        .keyboardType(.numberPad)
                }

                if appState.isVendorUnlocked {
                    Section("Media, NAT & Standby") {
                        Picker("Audio Codec", selection: $draft.codecPreference) {
                            ForEach(SipCodec.allCases) { item in
                                Text(item.label).tag(item)
                            }
                        }
                        Toggle("Use STUN Server for NAT", isOn: $draft.useStun)
                            .tint(Color("LinkPrimary"))
                        if draft.useStun {
                            TextField("STUN Server (host:port)", text: $draft.stunServer)
                                .textInputAutocapitalization(.never)
                                .autocorrectionDisabled()
                        }
                        Stepper("Register Interval: \(draft.registerIntervalSec)s", value: $draft.registerIntervalSec, in: 30...3600, step: 30)
                        Toggle("Link*Go* gateway pilot", isOn: $linkGoGateway)
                            .onChange(of: linkGoGateway) { _, enabled in
                                if enabled { draft.enablePushWake = true }
                            }
                        if linkGoGateway {
                            Text("Use the gateway hostname and generated gateway password only. This account enrolls this iPhone for incoming calls over HTTPS.")
                                .font(.footnote)
                        }
                        Toggle("VoIP Push Wake", isOn: $draft.enablePushWake)
                            .tint(Color("LinkPrimary"))
                        if !linkGoGateway {
                            Text(draft.enablePushWake
                                 ? "Requires a provider that supports push for LinkGo. Turn off for Panasonic NS direct SIP."
                                 : "Direct SIP uses the PBX settings above. If iOS suspends LinkGo, incoming calls can be missed.")
                                .font(.footnote)
                                .foregroundStyle(.secondary)
                        }
                    }
                }
            }
            .onChange(of: appState.isVendorUnlocked) { _, unlocked in
                guard !unlocked else { return }
                let restored = draft.customerEdit(of: existing)
                if draft.transport != restored.transport { portText = String(restored.port) }
                draft = restored
                linkGoGateway = restored.linkGoGateway == true
            }
            .alert("Account not saved", isPresented: Binding(
                get: { saveError != nil }, set: { if !$0 { saveError = nil } }
            )) {
                Button("OK", role: .cancel) {}
            } message: { Text(saveError ?? "") }
            .navigationTitle(requiresPassword ? "Complete SIP Account" : (existing == nil ? "Add SIP Account" : "Edit SIP Account"))
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("Cancel") { dismiss() }
                }
                ToolbarItem(placement: .confirmationAction) {
                    Button("Save") {
                        let parsedPort = Int(portText) ?? draft.transport.defaultPort
                        var config = appState.isVendorUnlocked ? draft : draft.customerEdit(of: existing)
                        config.username = draft.username.trimmingCharacters(in: .whitespaces)
                        config.domain = draft.domain.trimmingCharacters(in: .whitespaces)
                        config.label = draft.label.trimmingCharacters(in: .whitespaces)
                        if config.label.isEmpty { config.label = config.sipAddress }
                        config.authUsername = draft.authUsername.trimmingCharacters(in: .whitespaces)
                        config.port = (1...65535).contains(parsedPort) ? parsedPort : config.transport.defaultPort
                        if appState.isVendorUnlocked {
                            config.outboundProxy = draft.outboundProxy.trimmingCharacters(in: .whitespaces)
                            config.stunServer = draft.stunServer.trimmingCharacters(in: .whitespaces)
                            if config.stunServer.isEmpty { config.stunServer = "stun.l.google.com:19302" }
                            config.linkGoGateway = linkGoGateway
                        }
                        config.isActive = true
                        saveError = onSave(config)
                        if saveError == nil { dismiss() }
                    }
                    .disabled(draft.username.trimmingCharacters(in: .whitespaces).isEmpty
                              || draft.domain.trimmingCharacters(in: .whitespaces).isEmpty
                              || (requiresPassword && (draft.password.isEmpty || !AccountQrCodec.validField(draft.password))))
                }
            }
        }
    }
}

// MARK: - QR Share Sheet

struct QrShareSheetView: View {
    let account: SipAccountConfig
    @EnvironmentObject private var appState: LinkGoViewModel

    @Environment(\.dismiss) private var dismiss
    @State private var includePassword = true
    @State private var revealPassword = false
    @State private var showShareSheet = false
    @State private var copiedFeedback = false

    private var payload: String {
        AccountQrCodec.encode(account, includePassword: includePassword)
    }

    var body: some View {
        NavigationStack {
            ScrollView {
                VStack(spacing: 16) {
                    Text(account.displayName(vendor: appState.isVendorUnlocked))
                        .font(.title2.weight(.bold))

                    Text(account.displayDetails(vendor: appState.isVendorUnlocked))
                        .font(.subheadline)
                        .foregroundStyle(.secondary)

                    if let qr = AccountQrCodec.generateQrImage(from: payload, size: 250) {
                        Image(uiImage: qr)
                            .interpolation(.none)
                            .resizable()
                            .scaledToFit()
                            .frame(width: 240, height: 240)
                            .padding(16)
                            .background(.white)
                            .clipShape(RoundedRectangle(cornerRadius: 20, style: .continuous))
                            .shadow(radius: 6)
                    } else {
                        Text("Unable to make a QR code. Check the account for invalid fields or an unusually long value.")
                            .foregroundStyle(.red)
                    }

                    if includePassword && !account.password.isEmpty {
                        HStack(spacing: 8) {
                            Image(systemName: "exclamationmark.shield.fill")
                                .foregroundStyle(Color("LinkTertiary"))
                            Text("This QR code contains your SIP password. Only share it with trusted devices.")
                                .font(.caption)
                                .foregroundStyle(.secondary)
                        }
                        .padding(10)
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .background(Color("LinkTertiary").opacity(0.12))
                        .clipShape(RoundedRectangle(cornerRadius: 12, style: .continuous))
                    }

                    if appState.isVendorUnlocked {
                        Toggle("Include SIP Password in QR", isOn: $includePassword)
                            .tint(Color("LinkPrimary"))
                    }

                    // Credential Summary Card
                    VStack(alignment: .leading, spacing: 6) {
                        summaryRow("Username", appState.isVendorUnlocked ? account.username : account.extensionNumber)
                        if appState.isVendorUnlocked {
                            summaryRow("Domain", account.domain)
                            summaryRow("Transport", "\(account.transport.rawValue):\(account.port)")
                        }
                        HStack {
                            Text("Password")
                                .font(.caption)
                                .foregroundStyle(.secondary)
                            Spacer()
                            Text(revealPassword ? (account.password.isEmpty ? "(empty)" : account.password) : String(repeating: "•", count: max(6, min(14, account.password.count))))
                                .font(.caption.monospaced())
                            Button {
                                revealPassword.toggle()
                            } label: {
                                Image(systemName: revealPassword ? "eye.slash" : "eye")
                                    .font(.caption)
                            }
                        }
                    }
                    .padding(12)
                    .background(Color(.secondarySystemGroupedBackground))
                    .clipShape(RoundedRectangle(cornerRadius: 14, style: .continuous))

                    HStack(spacing: 12) {
                        Button {
                            UIPasteboard.general.string = payload
                            copiedFeedback = true
                            DispatchQueue.main.asyncAfter(deadline: .now() + 2) {
                                copiedFeedback = false
                            }
                        } label: {
                            Label(copiedFeedback ? "Copied!" : "Copy Link", systemImage: copiedFeedback ? "checkmark" : "doc.on.doc")
                                .frame(maxWidth: .infinity)
                                .padding(.vertical, 10)
                        }
                        .buttonStyle(.bordered)

                        Button {
                            showShareSheet = true
                        } label: {
                            Label("Share QR Card", systemImage: "square.and.arrow.up")
                                .frame(maxWidth: .infinity)
                                .padding(.vertical, 10)
                        }
                        .buttonStyle(.borderedProminent)
                        .tint(Color("LinkPrimary"))
                    }
                    .disabled(payload.isEmpty)
                }
                .padding()
            }
            .navigationTitle("Share Provisioning QR")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .confirmationAction) {
                    Button("Done") { dismiss() }
                }
            }
            .sheet(isPresented: $showShareSheet) {
                if let card = AccountQrCodec.generateShareableQrCard(for: account, includePassword: includePassword, vendor: appState.isVendorUnlocked) {
                    DiagnosticShareSheet(items: [card, payload])
                } else {
                    DiagnosticShareSheet(items: [payload])
                }
            }
        }
    }

    private func summaryRow(_ key: String, _ value: String) -> some View {
        HStack {
            Text(key)
                .font(.caption)
                .foregroundStyle(.secondary)
            Spacer()
            Text(value)
                .font(.caption.weight(.semibold))
        }
    }
}

/// Links opened from other apps or pasted into the importer require explicit approval.
struct ProvisioningReview: View {
    @EnvironmentObject private var appState: LinkGoViewModel
    @AppStorage("linkgo_show_managed_setup") private var managedByDefault = true
    @Environment(\.dismiss) private var dismiss
    let account: SipAccountConfig
    var scannedInApp = false
    var onImported: () -> Void = {}
    @State private var errorMessage: String?
    @State private var connectionReviewed = false

    var body: some View {
        if AccountQrCodec.route(account, managedByDefault: managedByDefault, scannedInApp: scannedInApp) == .managed {
            ManagedSetupView(existing: account, onConnected: onImported)
        } else if account.password.isEmpty && ((!managedByDefault && scannedInApp && account.linkGoGateway != true) || connectionReviewed) {
            // Use the scanned account as the baseline so vendor-only settings survive Save.
            AccountEditorView(existing: account, requiresPassword: true, onSave: importAccount)
        } else {
            confirmation
        }
    }

    private func importAccount(_ saved: SipAccountConfig) -> String? {
        if saved.linkGoGateway == true && !AccountQrCodec.validGatewayPassword(saved.password) {
            return "Enter the 48-character hexadecimal password for this gateway."
        }
        if let message = appState.saveAccount(saved) { return message }
        appState.showBanner("Imported \(saved.displayName(vendor: appState.isVendorUnlocked))")
        onImported()
        return nil
    }

    private var confirmation: some View {
        NavigationStack {
            Form {
                Section("Review the connection") {
                    CustomerServiceNotice()
                    LabeledContent("Extension", value: account.username)
                    LabeledContent(account.linkGoGateway == true ? "Gateway host" : "PBX host", value: account.domain)
                    LabeledContent("Port", value: String(account.port))
                    LabeledContent("Transport", value: account.transport.rawValue)
                    LabeledContent("Connection", value: account.linkGoGateway == true ? "Gateway" : "Direct SIP")
                    if !account.outboundProxy.isEmpty {
                        LabeledContent("Outbound proxy", value: account.outboundProxy)
                    }
                    if account.useStun { LabeledContent("STUN server", value: account.stunServer) }
                }
                Section {
                    if managedByDefault && account.linkGoGateway != true {
                        Text("This account requires direct SIP. Incoming calls may be missed while the iPhone is locked.")
                    }
                    if account.linkGoGateway == true && account.enablePushWake {
                        Text("This gateway will receive your iPhone’s VoIP push token over HTTPS so it can wake Link*Go* for incoming calls. Only approve a gateway you trust.")
                    }
                    Text("Importing makes this your active line and registers it with the server shown above.")
                    if let errorMessage { Text(errorMessage).foregroundStyle(.red) }
                    Button(account.password.isEmpty ? "Continue to Password" : "Import and Activate") {
                        if account.password.isEmpty {
                            connectionReviewed = true
                            return
                        }
                        errorMessage = importAccount(account)
                        if errorMessage == nil { dismiss() }
                    }
                }
            }
            .navigationTitle("Review SIP Account")
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("Cancel") { dismiss() }
                }
            }
        }
    }
}

// MARK: - QR Scanner / Photo Import / Paste Sheet

private struct ManagedSetupView: View {
    @EnvironmentObject private var appState: LinkGoViewModel
    @Environment(\.dismiss) private var dismiss
    @State private var draft: SipAccountConfig
    @State private var port: String
    @State private var scanning = false
    @State private var error: String?
    @State private var activation: Task<Void, Never>?
    private let onConnected: () -> Void

    init(existing: SipAccountConfig?, onConnected: @escaping () -> Void = {}) {
        self.onConnected = onConnected
        let account = existing ?? SipAccountConfig.newAccount()
        _draft = State(initialValue: account)
        _port = State(initialValue: String(account.port))
    }

    var body: some View {
        NavigationStack {
            Form {
                Section {
                    CustomerServiceNotice()
                    Button { scanning = true } label: {
                        Label("Scan or Import PBX QR", systemImage: "qrcode.viewfinder")
                    }
                    TextField("Account name (optional)", text: $draft.label)
                    TextField("PBX IPv4 address", text: $draft.domain).keyboardType(.decimalPad)
                    TextField("SIP port", text: $port).keyboardType(.numberPad)
                    TextField("Extension", text: $draft.username).keyboardType(.numberPad)
                    TextField("Auth ID (if different)", text: $draft.authUsername)
                    SecureField("PBX password", text: $draft.password).textContentType(.password)
                } footer: {
                    Text("ConnectedLink receives your login over HTTPS and stores it after the PBX accepts registration. Connecting may move calls from another phone using this extension.")
                }
                if let error { Text(error).foregroundStyle(.red) }
                Button {
                    draft.port = Int(port) ?? 0
                    error = nil
                    activation = Task { @MainActor in
                        let message = await appState.activateManaged(draft)
                        guard !Task.isCancelled else { return }
                        activation = nil
                        if let message {
                            error = message
                        } else {
                            onConnected()
                            dismiss()
                        }
                    }
                } label: {
                    if activation == nil { Text("Connect") } else { ProgressView("Connecting…") }
                }
                .disabled(draft.password.isEmpty || draft.domain.isEmpty || draft.username.isEmpty)
            }
            .disabled(activation != nil)
            .textInputAutocapitalization(.never)
            .autocorrectionDisabled()
            .navigationTitle("Managed PBX")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("Cancel") { activation?.cancel(); dismiss() }
                }
            }
            .sheet(isPresented: $scanning) {
                QrScannerSheetView(onManagedInput: { scanned in
                    var account = scanned
                    account.id = draft.id
                    draft = account
                    port = String(account.port)
                    error = nil
                })
            }
            .interactiveDismissDisabled(activation != nil)
            .onDisappear { activation?.cancel() }
        }
    }
}

struct QrScannerSheetView: View {
    @AppStorage("linkgo_show_managed_setup") private var managedByDefault = true
    var onManagedInput: ((SipAccountConfig) -> Void)? = nil
    enum ImportMode: String, CaseIterable, Identifiable {
        case camera = "Camera"
        case photo = "From Photos"
        case paste = "Paste Link"
        var id: String { rawValue }
    }

    @EnvironmentObject private var appState: LinkGoViewModel
    @State private var reviewAccount: SipAccountConfig?
    @State private var importComplete = false
    @State private var retryQR: SipAccountConfig?
    @State private var cameraPaused = false

    private func importQR(_ payload: String) {
        guard !importComplete, reviewAccount == nil else { return }
        retryQR = nil
        errorMessage = nil
        guard let account = AccountQrCodec.decode(payload) else {
            errorMessage = "Invalid LinkGo or SIP account QR code."
            return
        }
        if let onManagedInput {
            guard ManagedLogin.supportsPBX(account) else {
                errorMessage = "Use a PBX QR with an IPv4 address, a numeric extension and UDP without a proxy."
                return
            }
            importComplete = true
            onManagedInput(account)
            dismiss()
        } else if AccountQrCodec.route(account, managedByDefault: managedByDefault, scannedInApp: mode != .paste) == .directActivation {
            saveQR(account)
        } else {
            reviewAccount = account
        }
    }

    private func saveQR(_ account: SipAccountConfig) {
        errorMessage = appState.saveAccount(account)
        if errorMessage != nil {
            retryQR = account
            return
        }
        retryQR = nil
        importComplete = true
        appState.showBanner("Imported \(account.displayName(vendor: appState.isVendorUnlocked))")
        dismiss()
    }
    @Environment(\.dismiss) private var dismiss

    @State private var mode: ImportMode = .camera
    @State private var cameraAuthStatus: AVAuthorizationStatus = AVCaptureDevice.authorizationStatus(for: .video)
    @State private var selectedPhotoItem: PhotosPickerItem? = nil
    @State private var pasteInput: String = ""
    @State private var errorMessage: String? = nil

    var body: some View {
        NavigationStack {
            VStack(spacing: 14) {
                Picker("Import Method", selection: $mode) {
                    ForEach(ImportMode.allCases) { item in
                        Text(item.rawValue).tag(item)
                    }
                }
                .pickerStyle(.segmented)
                .padding(.horizontal)

                if let errorMessage = errorMessage {
                    Label(errorMessage, systemImage: "exclamationmark.triangle.fill")
                        .font(.caption.weight(.semibold))
                        .foregroundStyle(.red)
                        .padding(.horizontal)
                }

                if let retryQR {
                    Button("Retry Import") { saveQR(retryQR) }
                }

                switch mode {
                case .camera:
                    cameraSection
                case .photo:
                    photoImportSection
                case .paste:
                    pasteImportSection
                }
            }
            .padding(.top, 8)
            .sheet(item: $reviewAccount, onDismiss: {
                if importComplete { dismiss() }
            }) { account in
                ProvisioningReview(account: account, scannedInApp: mode != .paste) { importComplete = true }
            }
            .onChange(of: mode) { _, _ in
                retryQR = nil
                errorMessage = nil
                cameraPaused = false
            }
            .navigationTitle("Import SIP QR")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("Close") { dismiss() }
                }
            }
            .onAppear {
                checkCameraPermission()
            }
        }
    }

    @ViewBuilder
    private var cameraSection: some View {
        if cameraPaused {
            Spacer()
            Button {
                errorMessage = nil
                retryQR = nil
                cameraPaused = false
            } label: {
                Label("Scan Again", systemImage: "qrcode.viewfinder")
            }
            .buttonStyle(.borderedProminent)
            Spacer()
        } else if cameraAuthStatus == .authorized {
            ZStack {
                QrCameraView { code in
                    guard mode == .camera, !cameraPaused else { return }
                    cameraPaused = true
                    importQR(code)
                }
                .clipShape(RoundedRectangle(cornerRadius: 20, style: .continuous))
                .padding(.horizontal)

                RoundedRectangle(cornerRadius: 18, style: .continuous)
                    .stroke(Color("LinkPrimary"), lineWidth: 3)
                    .frame(width: 230, height: 230)
            }
            .padding(.bottom, 16)
        } else if cameraAuthStatus == .notDetermined {
            VStack(spacing: 12) {
                Spacer()
                Image(systemName: "camera.viewfinder")
                    .font(.system(size: 48))
                    .foregroundStyle(Color("LinkPrimary"))
                Text("Camera Access Needed")
                    .font(.headline)
                Text("Allow camera access to scan a Link*Go* provisioning QR code, or switch to From Photos / Paste Link above.")
                    .font(.subheadline)
                    .foregroundStyle(.secondary)
                    .multilineTextAlignment(.center)
                    .padding(.horizontal, 28)
                Button("Allow Camera") {
                    AVCaptureDevice.requestAccess(for: .video) { granted in
                        DispatchQueue.main.async {
                            cameraAuthStatus = granted ? .authorized : .denied
                        }
                    }
                }
                .buttonStyle(.borderedProminent)
                .tint(Color("LinkPrimary"))
                Spacer()
            }
        } else {
            ContentUnavailableView {
                Label("Camera Access Denied", systemImage: "camera.slash")
            } description: {
                Text("Enable Camera access in iOS Settings, or use \"From Photos\" or \"Paste Link\" above.")
            } actions: {
                Button("Open iOS Settings") {
                    if let url = URL(string: UIApplication.openSettingsURLString) {
                        UIApplication.shared.open(url)
                    }
                }
                .buttonStyle(.borderedProminent)
            }
        }
    }

    private var photoImportSection: some View {
        VStack(spacing: 16) {
            Spacer()
            Image(systemName: "photo.badge.plus")
                .font(.system(size: 52))
                .foregroundStyle(Color("LinkPrimary"))
            Text("Import QR Code Image")
                .font(.headline)
            Text("Choose a screenshot or saved Link*Go* QR provisioning card from your Photo Library.")
                .font(.subheadline)
                .foregroundStyle(.secondary)
                .multilineTextAlignment(.center)
                .padding(.horizontal, 28)

            PhotosPicker(selection: $selectedPhotoItem, matching: .images) {
                Label("Choose Photo from Library", systemImage: "photo.on.rectangle")
                    .font(.headline)
                    .padding(.horizontal, 20)
                    .padding(.vertical, 12)
            }
            .buttonStyle(.borderedProminent)
            .tint(Color("LinkPrimary"))
            .onChange(of: selectedPhotoItem) { _, newItem in
                guard let newItem = newItem else { return }
                Task {
                    defer { selectedPhotoItem = nil }
                    if let data = try? await newItem.loadTransferable(type: Data.self),
                       let image = UIImage(data: data),
                       let payload = AccountQrCodec.decodeQrPayload(from: image) {
                        guard mode == .photo else { return }
                        importQR(payload)
                    } else {
                        errorMessage = "No readable QR code was found in that image."
                    }
                }
            }
            Spacer()
        }
    }

    private var pasteImportSection: some View {
        VStack(alignment: .leading, spacing: 12) {
            Text("Paste a `linkgo://`, `sip:`, `sips:`, or JSON provisioning payload:")
                .font(.subheadline)
                .foregroundStyle(.secondary)

            TextEditor(text: $pasteInput)
                .font(.system(.callout, design: .monospaced))
                .frame(minHeight: 130, maxHeight: 200)
                .padding(8)
                .background(Color(.secondarySystemGroupedBackground))
                .clipShape(RoundedRectangle(cornerRadius: 12, style: .continuous))
                .overlay(
                    RoundedRectangle(cornerRadius: 12, style: .continuous)
                        .stroke(Color(.separator), lineWidth: 1)
                )

            HStack(spacing: 12) {
                Button {
                    if let clip = UIPasteboard.general.string {
                        pasteInput = clip
                        errorMessage = nil
                    }
                } label: {
                    Label("Paste from Clipboard", systemImage: "doc.on.clipboard")
                }
                .buttonStyle(.bordered)

                Spacer()

                Button {
                    importQR(pasteInput)
                } label: {
                    Text("Review Account")
                        .fontWeight(.semibold)
                }
                .buttonStyle(.borderedProminent)
                .tint(Color("LinkPrimary"))
                .disabled(pasteInput.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
            }

            Spacer()
        }
        .padding(.horizontal)
    }

    private func checkCameraPermission() {
        cameraAuthStatus = AVCaptureDevice.authorizationStatus(for: .video)
        if cameraAuthStatus == .notDetermined {
            AVCaptureDevice.requestAccess(for: .video) { granted in
                DispatchQueue.main.async {
                    cameraAuthStatus = granted ? .authorized : .denied
                }
            }
        }
    }
}

private final class CameraPreviewController: UIViewController {
    var previewLayer: AVCaptureVideoPreviewLayer?

    override func viewDidLayoutSubviews() {
        super.viewDidLayoutSubviews()
        previewLayer?.frame = view.bounds
    }
}

private struct QrCameraView: UIViewControllerRepresentable {
    let onCodeScanned: (String) -> Void

    func makeCoordinator() -> Coordinator { Coordinator(onCodeScanned: onCodeScanned) }

    func makeUIViewController(context: Context) -> CameraPreviewController {
        let controller = CameraPreviewController()
        let session = AVCaptureSession()

        guard let videoCaptureDevice = AVCaptureDevice.default(for: .video),
              let videoInput = try? AVCaptureDeviceInput(device: videoCaptureDevice),
              session.canAddInput(videoInput) else {
            return controller
        }
        session.addInput(videoInput)

        let metadataOutput = AVCaptureMetadataOutput()
        if session.canAddOutput(metadataOutput) {
            session.addOutput(metadataOutput)
            metadataOutput.setMetadataObjectsDelegate(context.coordinator, queue: .main)
            metadataOutput.metadataObjectTypes = [.qr]
        }

        let previewLayer = AVCaptureVideoPreviewLayer(session: session)
        previewLayer.frame = controller.view.bounds
        previewLayer.videoGravity = .resizeAspectFill
        controller.view.layer.addSublayer(previewLayer)
        controller.previewLayer = previewLayer

        context.coordinator.start(session)
        return controller
    }

    func updateUIViewController(_ uiViewController: CameraPreviewController, context: Context) {}

    static func dismantleUIViewController(_ uiViewController: CameraPreviewController, coordinator: Coordinator) {
        coordinator.stop()
    }

    final class Coordinator: NSObject, AVCaptureMetadataOutputObjectsDelegate {
        let onCodeScanned: (String) -> Void
        private let cameraQueue = DispatchQueue(label: "net.ConnectedLink.LinkGoiOS.qrCamera", qos: .userInitiated)
        private var session: AVCaptureSession?
        private var didScan = false

        init(onCodeScanned: @escaping (String) -> Void) {
            self.onCodeScanned = onCodeScanned
        }

        func start(_ session: AVCaptureSession) {
            self.session = session
            cameraQueue.async { session.startRunning() }
        }

        // Both capture operations can block. Queue one stop after startup even
        // when SwiftUI removes the preview during a successful scan.
        func stop() {
            didScan = true
            guard let camera = session else { return }
            session = nil
            cameraQueue.async { camera.stopRunning() }
        }

        func metadataOutput(_ output: AVCaptureMetadataOutput, didOutput metadataObjects: [AVMetadataObject], from connection: AVCaptureConnection) {
            guard !didScan,
                  let obj = metadataObjects.first as? AVMetadataMachineReadableCodeObject,
                  let value = obj.stringValue else { return }
            stop()
            onCodeScanned(value)
        }
    }
}

// MARK: - Structured SIP Trace Log Viewer

struct SipLogsView: View {
    @EnvironmentObject var appState: LinkGoViewModel
    @State private var expandedIds: Set<UUID> = []

    private static let tsFmt: DateFormatter = {
        let df = DateFormatter()
        df.dateFormat = "HH:mm:ss.SSS"
        return df
    }()

    var body: some View {
        List(appState.sipLogEntries) { entry in
            VStack(alignment: .leading, spacing: 4) {
                HStack(spacing: 6) {
                    Text(entry.direction.rawValue)
                        .font(.caption2.weight(.heavy))
                        .padding(.horizontal, 6)
                        .padding(.vertical, 2)
                        .background(badgeColor(for: entry.direction).opacity(0.18))
                        .foregroundStyle(badgeColor(for: entry.direction))
                        .clipShape(Capsule())

                    Text(Self.tsFmt.string(from: entry.timestamp))
                        .font(.caption2.monospacedDigit())
                        .foregroundStyle(.secondary)

                    Spacer()

                    if !entry.detail.isEmpty {
                        Image(systemName: expandedIds.contains(entry.id) ? "chevron.up" : "chevron.down")
                            .font(.caption2)
                            .foregroundStyle(.secondary)
                    }
                }

                Text(entry.summary)
                    .font(.system(.caption, design: .monospaced))
                    .foregroundStyle(.primary)

                if expandedIds.contains(entry.id), !entry.detail.isEmpty {
                    Text(entry.detail)
                        .font(.system(.caption2, design: .monospaced))
                        .foregroundStyle(.secondary)
                        .padding(8)
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .background(Color(.secondarySystemGroupedBackground))
                        .clipShape(RoundedRectangle(cornerRadius: 8, style: .continuous))
                }
            }
            .contentShape(Rectangle())
            .onTapGesture {
                guard !entry.detail.isEmpty else { return }
                if expandedIds.contains(entry.id) {
                    expandedIds.remove(entry.id)
                } else {
                    expandedIds.insert(entry.id)
                }
            }
        }
        .navigationTitle("SIP Trace Logs")
        .toolbar {
            ToolbarItemGroup(placement: .topBarTrailing) {
                Button {
                    UIPasteboard.general.string = appState.formattedSipLogsText()
                    appState.showBanner("Copied SIP logs to clipboard")
                } label: {
                    Image(systemName: "doc.on.doc")
                }
                Button(role: .destructive) {
                    appState.clearSipLogs()
                } label: {
                    Image(systemName: "trash")
                }
            }
        }
    }

    private func badgeColor(for dir: SipLogDirection) -> Color {
        switch dir {
        case .tx: return Color("LinkPrimary")
        case .rx: return Color("StatusReadyGreen")
        case .sys: return .secondary
        case .err: return .red
        }
    }
}

private struct RegistrationHistoryView: View {
    @EnvironmentObject var appState: LinkGoViewModel
    @State private var entries = RegistrationHistory.entries

    var body: some View {
        Group {
            if appState.isVendorUnlocked {
                List {
                    Section("Most recent first · UTC · last 250 events") {
                        ForEach(entries.indices.reversed(), id: \.self) { index in
                            Text(verbatim: entries[index])
                                .font(.caption.monospaced())
                        }
                    }
                }
                .refreshable { entries = RegistrationHistory.entries }
                .toolbar {
                    ShareLink(item: entries.joined(separator: "\n")) { Image(systemName: "square.and.arrow.up") }
                    Button("Clear", role: .destructive) {
                        RegistrationHistory.clear()
                        entries = []
                    }
                }
                .task {
                    while !Task.isCancelled {
                        entries = RegistrationHistory.entries
                        do { try await Task.sleep(for: .seconds(2)) } catch { break }
                    }
                }
            } else {
                Text("Unlock Vendor Mode to view registration history.")
            }
        }
        .navigationTitle("Registration History")
    }
}
