import SwiftUI
import AVKit
import UIKit

struct ActiveCallOverlayView: View {
    @EnvironmentObject var appState: LinkGoViewModel
    let initialCall: ActiveCallSession
    private var call: ActiveCallSession { appState.activeCall ?? initialCall }

    @State private var showDtmfPad = false
    @State private var showTransferSheet = false
    @State private var transferContacts: [LinkGoContact] = []
    @State private var now = Date()
    @State private var pulseRing = false

    var body: some View {
        ZStack {
            LinearGradient(
                colors: [Color("BrandBackgroundDark"), Color.black],
                startPoint: .top,
                endPoint: .bottom
            )
            .ignoresSafeArea()

            VStack(spacing: 8) {
                GeometryReader { space in
                    ScrollView {
                        VStack(spacing: showDtmfPad ? 8 : 12) {
                            topStatusBadges
                            Spacer(minLength: 0)
                            callerIdentitySection

                            if call.state == .connected && !call.isMuted && !call.isOnHold {
                                CallWaveformView()
                                    .frame(height: 36)
                            }

                            if appState.isVendorUnlocked && appState.showTroubleshootingInfo && call.state != .incoming {
                                troubleshootingPill
                            }

                            Spacer(minLength: 0)
                            if call.state == .incoming {
                                incomingCallControls
                            } else if showDtmfPad {
                                inCallDtmfPad
                            } else {
                                activeCallControlGrid
                            }
                        }
                        .frame(maxWidth: .infinity, minHeight: space.size.height)
                    }
                    .scrollBounceBehavior(.basedOnSize)
                }
                if call.state != .incoming {
                    hangupButton
                        .accessibilityLabel("End Call")
                        .fixedSize()
                }
            }
            .padding(.horizontal, 16)
            .padding(.vertical, 8)
        }
        .task {
            while !Task.isCancelled {
                try? await Task.sleep(for: .seconds(1))
                now = Date()
            }
        }
        .onAppear {
            UIApplication.shared.isIdleTimerDisabled = true
            pulseRing = true
        }
        .onDisappear {
            UIApplication.shared.isIdleTimerDisabled = false
        }
        .sheet(isPresented: $showTransferSheet) {
            CallTransferSheetView(contacts: transferContacts) { destination in
                appState.transferActiveCall(to: destination)
            }
        }
    }

    // MARK: - Top Status Badges

    private var topStatusBadges: some View {
        VStack(spacing: 8) {
            if call.state == .incoming {
                Text("LINKGO VOICE LINE RINGING")
                    .font(.caption.weight(.heavy))
                    .tracking(1.0)
                    .padding(.horizontal, 14)
                    .padding(.vertical, 6)
                    .background(Color("LinkPrimary").opacity(0.25))
                    .foregroundStyle(Color("LinkPrimary"))
                    .clipShape(Capsule())
            }

            if call.isPausedForCellular {
                Label("PAUSED FOR CELLULAR CALL — AUTO-RESUMES WHEN DONE", systemImage: "phone.arrow.down.left")
                    .font(.caption2.weight(.bold))
                    .padding(.horizontal, 12)
                    .padding(.vertical, 6)
                    .background(Color("LinkTertiary").opacity(0.25))
                    .foregroundStyle(Color("LinkTertiary"))
                    .clipShape(Capsule())
            } else if call.isOnHold {
                Label("CALL ON HOLD", systemImage: "pause.circle.fill")
                    .font(.caption.weight(.bold))
                    .padding(.horizontal, 12)
                    .padding(.vertical, 6)
                    .background(Color("LinkTertiary").opacity(0.25))
                    .foregroundStyle(Color("LinkTertiary"))
                    .clipShape(Capsule())
            }

            if call.isTransferring {
                Label("TRANSFERRING CALL...", systemImage: "arrow.triangle.branch")
                    .font(.caption.weight(.bold))
                    .padding(.horizontal, 12)
                    .padding(.vertical, 6)
                    .background(Color("LinkPrimary").opacity(0.25))
                    .foregroundStyle(Color("LinkPrimary"))
                    .clipShape(Capsule())
            }

            if appState.isDiagnosticCapturing {
                Label("DIAGNOSTIC AUDIO CAPTURE ACTIVE", systemImage: "waveform.circle.fill")
                    .font(.caption2.weight(.bold))
                    .padding(.horizontal, 12)
                    .padding(.vertical, 5)
                    .background(Color.red.opacity(0.28))
                    .foregroundStyle(.red)
                    .clipShape(Capsule())
            }
        }
    }

    // MARK: - Caller Identity

    private var callerName: String {
        if appState.isVendorUnlocked { return call.remoteDisplayName }
        return Self.publicCallerName(call.remoteDisplayName)
    }

    static func publicCallerName(_ name: String) -> String {
        let text = name.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !text.isEmpty else { return "Unknown caller" }
        guard text.contains("@") || text.localizedCaseInsensitiveContains("sip:") ||
              text.localizedCaseInsensitiveContains("sips:") else { return text }
        let user = text.components(separatedBy: "<").last?
            .components(separatedBy: "@").first?
            .components(separatedBy: ":").last?
            .components(separatedBy: CharacterSet(charactersIn: ";?>")).first ?? ""
        guard !user.isEmpty, user.allSatisfy({ $0.isNumber || "+*#".contains($0) }) else {
            return "Unknown caller"
        }
        return user
    }

    private var callerSubtitle: String {
        if !call.dtmfDigitsSent.isEmpty { return "DTMF: \(call.dtmfDigitsSent)" }
        if appState.isVendorUnlocked { return call.remoteUri }
        return call.direction == .inbound ? "Incoming call" : "Outgoing call"
    }

    private var callerIdentitySection: some View {
        VStack(spacing: 10) {
            if !showDtmfPad {
                ZStack {
                    if call.state == .incoming || call.state == .ringing {
                        Circle()
                            .stroke(Color("LinkPrimary").opacity(0.35), lineWidth: 3)
                            .frame(width: 112, height: 112)
                            .scaleEffect(pulseRing ? 1.25 : 0.92)
                            .opacity(pulseRing ? 0.0 : 0.9)
                            .animation(.easeOut(duration: 1.4).repeatForever(autoreverses: false), value: pulseRing)
                    }

                    Circle()
                        .fill(Color("LinkPrimary").opacity(0.22))
                        .frame(width: 92, height: 92)

                    Text(String(callerName.prefix(1)).uppercased())
                        .font(.system(size: 38, weight: .bold))
                        .foregroundStyle(Color("LinkPrimary"))
                }
            }

            Text(verbatim: callerName)
                .font(.title.weight(.bold))
                .foregroundStyle(.white)
                .multilineTextAlignment(.center)
                .lineLimit(2)

            // Replace the address in place so entering digits never moves the controls.
            Text(verbatim: callerSubtitle)
                .font(.system(.callout, design: .monospaced))
                .foregroundStyle(call.dtmfDigitsSent.isEmpty ? Color.white.opacity(0.65) : Color("LinkTertiary"))
                .lineLimit(1)
                .truncationMode(.head)
                .frame(maxWidth: .infinity)

            Text(callStatusText)
                .font(.system(.title3, design: .monospaced).weight(.semibold))
                .foregroundStyle(call.state == .connected ? Color("CallAcceptGreen") : Color("LinkPrimary"))

            if !call.statusDetail.isEmpty && call.statusDetail != callStatusText &&
                (appState.isVendorUnlocked || ["Transfer failed", "Transfer unconfirmed",
                 "Transfer destination ringing…", "Call transferred", "Held by remote party",
                 "Transfer requested"].contains(call.statusDetail)) {
                Text(call.statusDetail)
                    .font(.caption)
                    .foregroundStyle(.white.opacity(0.55))
            }
        }
    }

    private var troubleshootingPill: some View {
        let t = call.telemetry
        let codec = !call.codecName.isEmpty ? call.codecName : (t.codec.isEmpty ? "Negotiating" : t.codec)
        return VStack(spacing: 4) {
            HStack(spacing: 12) {
                Text("Codec: \(codec)")
                Text("TX: \(t.packetsSent) pkts")
                Text("RX: \(t.packetsReceived) pkts")
            }
            HStack(spacing: 12) {
                Text("RTT: \(t.rttMs)ms")
                Text(String(format: "Jitter: %.1fms", t.jitterMs))
                Text("Loss: \(t.packetsLost)")
            }
            if call.mediaSummary.samples > 0 {
                Text("Mic \(t.micLevel)% · Playback \(t.playbackLevel)% · \(call.mediaSummary.output.rawValue)")
                    .multilineTextAlignment(.center)
            }
        }
        .font(.system(.caption2, design: .monospaced))
        .foregroundStyle(.white.opacity(0.82))
        .padding(.horizontal, 14)
        .padding(.vertical, 8)
        .background(Color.white.opacity(0.08))
        .clipShape(RoundedRectangle(cornerRadius: 12, style: .continuous))
    }

    // MARK: - Incoming Call Controls

    private var incomingCallControls: some View {
        HStack(spacing: 56) {
            VStack(spacing: 10) {
                Button {
                    appState.declineIncomingCall()
                } label: {
                    Image(systemName: "phone.down.fill")
                        .font(.title.weight(.bold))
                        .foregroundStyle(.white)
                        .frame(width: 74, height: 74)
                        .background(Color.red)
                        .clipShape(Circle())
                }
                Text("Decline")
                    .font(.subheadline.weight(.semibold))
                    .foregroundStyle(.white.opacity(0.85))
            }

            VStack(spacing: 10) {
                Button {
                    appState.answerIncomingCall()
                } label: {
                    Image(systemName: "phone.fill")
                        .font(.title.weight(.bold))
                        .foregroundStyle(.white)
                        .frame(width: 74, height: 74)
                        .background(Color("CallAcceptGreen"))
                        .clipShape(Circle())
                }
                Text("Answer")
                    .font(.subheadline.weight(.semibold))
                    .foregroundStyle(.white.opacity(0.85))
            }
        }
        .padding(.bottom, 16)
    }

    // MARK: - Active Call Controls

    private var activeCallControlGrid: some View {
        let btAvailable = CallKitAndPushManager.shared.isBluetoothRouteAvailable()
        return VStack(spacing: 18) {
            HStack(spacing: 24) {
                callActionButton(
                    icon: call.isMuted ? "mic.slash.fill" : "mic.fill",
                    label: call.isMuted ? "Unmute" : "Mute",
                    active: call.isMuted
                ) {
                    appState.toggleMute()
                }

                callActionButton(
                    icon: "circle.grid.3x3.fill",
                    label: "Keypad",
                    active: showDtmfPad
                ) {
                    showDtmfPad.toggle()
                }

                callActionButton(
                    icon: call.audioRoute == .speaker ? "speaker.wave.3.fill" : "speaker.wave.2.fill",
                    label: "Speaker",
                    active: call.audioRoute == .speaker
                ) {
                    appState.setAudioRoute(call.audioRoute == .speaker ? .earpiece : .speaker)
                }
            }

            HStack(spacing: 24) {
                callActionButton(
                    icon: call.isOnHold ? "play.fill" : "pause.fill",
                    label: call.isOnHold ? "Resume" : "Hold",
                    active: call.isOnHold
                ) {
                    appState.toggleHold()
                }
                .disabled(call.isTransferring)

                callActionButton(
                    icon: "arrow.triangle.branch",
                    label: "Transfer",
                    active: call.isTransferring
                ) {
                    transferContacts = appState.contacts
                    showTransferSheet = true
                }
                .disabled(call.isTransferring || call.connectedTime == nil)

                VStack(spacing: 6) {
                    ZStack {
                        Circle()
                            .fill(call.audioRoute == .bluetooth ? Color("LinkPrimary") : Color.white.opacity(0.14))
                            .frame(width: 64, height: 64)
                        AirPlayAudioRoutePicker()
                            .frame(width: 36, height: 36)
                    }
                    Text(btAvailable ? "Audio / BT" : "Audio Route")
                        .font(.caption)
                        .foregroundStyle(.white.opacity(0.85))
                }
            }
        }
    }

    private var inCallDtmfPad: some View {
        let rows = [
            ["1", "2", "3"],
            ["4", "5", "6"],
            ["7", "8", "9"],
            ["*", "0", "#"]
        ]
        return VStack(spacing: 12) {
            ForEach(rows, id: \.self) { row in
                HStack(spacing: 20) {
                    ForEach(row, id: \.self) { digit in
                        Button {
                            appState.sendDtmf(digit)
                        } label: {
                            Text(digit)
                                .font(.title2.weight(.semibold))
                                .foregroundStyle(.white)
                                .frame(width: 66, height: 54)
                                .background(Color.white.opacity(0.14))
                                .clipShape(RoundedRectangle(cornerRadius: 14, style: .continuous))
                        }
                    }
                }
            }

            Button("Hide Keypad") {
                showDtmfPad = false
            }
            .font(.subheadline.weight(.semibold))
            .foregroundStyle(Color("LinkPrimary"))
            .padding(.top, 4)
        }
    }

    private var hangupButton: some View {
        Button {
            appState.hangupCall()
        } label: {
            Image(systemName: "phone.down.fill")
                .font(.title.weight(.bold))
                .foregroundStyle(.white)
                .frame(width: 76, height: 76)
                .background(Color.red)
                .clipShape(Circle())
        }
        .padding(.top, 4)
    }

    private func callActionButton(icon: String, label: String, active: Bool, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            VStack(spacing: 6) {
                Image(systemName: icon)
                    .font(.title2)
                    .foregroundStyle(active ? .black : .white)
                    .frame(width: 64, height: 64)
                    .background(active ? Color.white : Color.white.opacity(0.14))
                    .clipShape(Circle())
                Text(label)
                    .font(.caption)
                    .foregroundStyle(.white.opacity(0.85))
            }
        }
    }

    private var callStatusText: String {
        switch call.state {
        case .dialing: return "Dialing..."
        case .ringing: return "Ringing..."
        case .incoming: return "Incoming Call"
        case .onHold: return call.isPausedForCellular ? "Paused (Cellular)" : "On Hold"
        case .ending: return "Ending..."
        case .connected:
            let elapsed = Int(now.timeIntervalSince(call.connectedTime ?? call.startTime))
            return String(format: "%02d:%02d", max(0, elapsed) / 60, max(0, elapsed) % 60)
        case .idle:
            return ""
        }
    }
}

/// Keep audio sampling local so the rest of the call screen updates at its normal rate.
private struct CallWaveformView: View {
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var samples = Array(repeating: 0.0, count: 9)

    var body: some View {
        HStack(spacing: 5) {
            ForEach(samples.indices, id: \.self) { index in
                Capsule()
                    .fill(index.isMultiple(of: 2) ? Color("LinkPrimary") : Color("LinkTertiary"))
                    .frame(width: 4, height: 5 + 29 * samples[index])
            }
        }
        .accessibilityHidden(true)
        .task(id: reduceMotion) { @MainActor in
            while !Task.isCancelled {
                let level = LinphoneSipBridge.shared.currentAudioLevel()
                withAnimation(reduceMotion ? nil : .easeInOut(duration: 0.1)) {
                    samples = Array(samples.dropFirst()) + [level]
                }
                do { try await Task.sleep(for: .milliseconds(reduceMotion ? 300 : 90)) }
                catch { return }
            }
        }
    }
}

/// Native iOS system audio route picker (Bluetooth HFP, AirPods, Speaker, iPhone Earpiece).
private struct AirPlayAudioRoutePicker: UIViewRepresentable {
    func makeUIView(context: Context) -> AVRoutePickerView {
        let picker = AVRoutePickerView()
        picker.tintColor = .white
        picker.activeTintColor = UIColor(named: "LinkPrimary") ?? .systemBlue
        picker.prioritizesVideoDevices = false
        return picker
    }

    func updateUIView(_ uiView: AVRoutePickerView, context: Context) {}
}

/// Blind Call Transfer (SIP REFER) sheet with searchable contacts and direct number entry.
private struct CallTransferSheetView: View {
    @Environment(\.dismiss) private var dismiss
    let contacts: [LinkGoContact]
    let onTransfer: (String) -> Void
    @State private var targetInput = ""
    @State private var filteredContacts: [LinkGoContact] = []
    @State private var search = TransferContactSearch()

    var body: some View {
        NavigationStack {
            VStack(spacing: 0) {
                HStack {
                    TextField("Extension or phone number", text: $targetInput)
                        .keyboardType(.phonePad)
                        .autocorrectionDisabled()
                        .textInputAutocapitalization(.never)
                        .textFieldStyle(.roundedBorder)
                    Button("Transfer") {
                        let dest = targetInput.trimmingCharacters(in: .whitespacesAndNewlines)
                        guard !dest.isEmpty else { return }
                        onTransfer(dest)
                        dismiss()
                    }
                    .buttonStyle(.borderedProminent)
                    .tint(Color("LinkPrimary"))
                    .disabled(targetInput.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
                }
                .padding()

                List {
                    Section("Contacts") {
                        ForEach(filteredContacts) { contact in
                            Button {
                                onTransfer(contact.number)
                                dismiss()
                            } label: {
                                HStack {
                                    VStack(alignment: .leading, spacing: 2) {
                                        Text(contact.name)
                                            .font(.body.weight(.semibold))
                                            .foregroundStyle(.primary)
                                        Text(contact.number)
                                            .font(.caption)
                                            .foregroundStyle(.secondary)
                                    }
                                    Spacer()
                                    Image(systemName: "arrow.triangle.branch")
                                        .foregroundStyle(Color("LinkPrimary"))
                                }
                            }
                        }
                    }
                }
            }
            .task(id: targetInput) {
                let query = targetInput.trimmingCharacters(in: .whitespacesAndNewlines)
                if !query.isEmpty {
                    do { try await Task.sleep(for: .milliseconds(150)) } catch { return }
                }
                let matches = await search.matches(query, contacts: contacts)
                guard !Task.isCancelled else { return }
                filteredContacts = matches
            }
            .navigationTitle("Transfer Call")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("Cancel") { dismiss() }
                }
            }
        }
    }
}

/// One immutable contact snapshot per sheet, independent of the call telemetry updates.
private actor TransferContactSearch {
    private var ordered: [LinkGoContact]?

    func matches(_ query: String, contacts: [LinkGoContact]) -> [LinkGoContact] {
        if ordered == nil {
            ordered = contacts.sorted { lhs, rhs in
                if lhs.isFavorite != rhs.isFavorite { return lhs.isFavorite }
                return lhs.name.localizedCaseInsensitiveCompare(rhs.name) == .orderedAscending
            }
        }
        guard let ordered, !Task.isCancelled else { return [] }
        if query.isEmpty { return ordered }
        var result: [LinkGoContact] = []
        for contact in ordered {
            if Task.isCancelled { return [] }
            if contact.number.localizedCaseInsensitiveContains(query) ||
                contact.name.localizedCaseInsensitiveContains(query) {
                result.append(contact)
            }
        }
        return result
    }
}
