import SwiftUI
import UIKit

struct KeypadView: View {
    @EnvironmentObject var appState: LinkGoViewModel
    @Binding var selectedTab: Int

    private let keys: [[(digit: String, letters: String)]] = [
        [("1", ""), ("2", "ABC"), ("3", "DEF")],
        [("4", "GHI"), ("5", "JKL"), ("6", "MNO")],
        [("7", "PQRS"), ("8", "TUV"), ("9", "WXYZ")],
        [("*", ""), ("0", "+"), ("#", "")]
    ]

    private var dialPlanPreview: DialPlanResult {
        DialPlanProcessor.resolve(appState.dialInput, settings: appState.dialPlanSettings)
    }

    var body: some View {
        GeometryReader { proxy in
            let isCompact = proxy.size.height < 690
            let keyHeight: CGFloat = isCompact ? 50 : 64
            let keyWidth: CGFloat = isCompact ? 80 : 86
            let keyCorner: CGFloat = isCompact ? 18 : 22
            let rowSpacing: CGFloat = isCompact ? 8 : 12
            let colSpacing: CGFloat = isCompact ? 14 : 18
            let callButtonSize: CGFloat = isCompact ? 64 : 72
            let sideButtonSize: CGFloat = isCompact ? 48 : 54
            let baseNumberSize: CGFloat = appState.dialInput.count > 13 ? (isCompact ? 20 : 24) : (isCompact ? 26 : 32)

            ZStack {
                Color("LinkBackground")
                    .ignoresSafeArea()

                VStack(spacing: isCompact ? 6 : 10) {
                    RegistrationStatusBar(selectedTab: $selectedTab)
                        .padding(.horizontal, 16)
                        .padding(.top, isCompact ? 6 : 10)

                    Spacer(minLength: 2)

                    // Dialed number display with Paste & Clear actions
                    VStack(spacing: isCompact ? 3 : 6) {
                        HStack(spacing: 8) {
                            Spacer(minLength: 0)
                            Text(appState.dialInput.isEmpty ? "Enter number or extension" : appState.dialInput)
                                .font(.system(size: baseNumberSize, weight: .semibold, design: .rounded))
                                .foregroundStyle(appState.dialInput.isEmpty ? Color("LinkOnSurfaceVariant").opacity(0.65) : Color("LinkOnSurface"))
                                .lineLimit(1)
                                .minimumScaleFactor(0.55)
                                .contextMenu {
                                    Button {
                                        pasteFromClipboard()
                                    } label: {
                                        Label("Paste Number", systemImage: "doc.on.clipboard")
                                    }
                                    if !appState.dialInput.isEmpty {
                                        Button(role: .destructive) {
                                            appState.dialInput = ""
                                        } label: {
                                            Label("Clear", systemImage: "xmark.circle")
                                        }
                                    }
                                }
                            Spacer(minLength: 0)
                            if appState.dialInput.isEmpty {
                                Button {
                                    pasteFromClipboard()
                                } label: {
                                    Label("Paste", systemImage: "doc.on.clipboard")
                                        .font(.caption.weight(.semibold))
                                        .padding(.horizontal, 10)
                                        .padding(.vertical, 5)
                                        .background(Color("LinkSecondaryContainer"))
                                        .foregroundStyle(Color("LinkOnSurface"))
                                        .clipShape(Capsule())
                                }
                                .buttonStyle(.plain)
                                .layoutPriority(1)
                            } else {
                                Button {
                                    appState.dialInput = ""
                                } label: {
                                    Image(systemName: "xmark.circle.fill")
                                        .font(.title3)
                                        .foregroundStyle(Color("LinkOnSurfaceVariant"))
                                }
                                .buttonStyle(.plain)
                            }
                        }

                        if !appState.dialInput.isEmpty {
                            if let contactName = appState.resolveContactName(for: appState.dialInput) {
                                Text(contactName)
                                    .font(.subheadline.weight(.semibold))
                                    .foregroundStyle(Color("LinkPrimary"))
                                    .lineLimit(1)
                            }

                            if dialPlanPreview.wasRewritten || (appState.isVendorUnlocked && appState.showTroubleshootingInfo) {
                                let targetDisplay: String = {
                                    if (appState.isVendorUnlocked && appState.showTroubleshootingInfo), let domain = appState.activeAccount?.domain {
                                        let target = dialPlanPreview.resolvedTarget
                                        return target.contains("@") ? "sip:\(target)" : "sip:\(target)@\(domain)"
                                    }
                                    return dialPlanPreview.resolvedTarget
                                }()

                                HStack(spacing: 6) {
                                    Image(systemName: "arrow.right.circle.fill")
                                        .font(.caption2)
                                    Text("Dialing: \(targetDisplay)")
                                        .font(.caption.weight(.semibold))
                                        .lineLimit(1)
                                    Text("(\(dialPlanPreview.appliedRuleLabel))")
                                        .font(.caption2)
                                        .foregroundStyle(.secondary)
                                        .lineLimit(1)
                                }
                                .foregroundStyle(Color("LinkPrimary"))
                                .padding(.horizontal, 10)
                                .padding(.vertical, 3)
                                .background(Color("LinkPrimary").opacity(0.10))
                                .clipShape(Capsule())
                            }
                        } else if !appState.lastDialedNumber.isEmpty {
                            Button {
                                appState.dialInput = appState.lastDialedNumber
                                appState.placeCall(rawInput: appState.lastDialedNumber)
                            } label: {
                                HStack(spacing: 6) {
                                    Image(systemName: "arrow.counterclockwise")
                                        .font(.caption.weight(.bold))
                                    Text("Redial \(appState.lastDialedNumber)")
                                        .font(.caption.weight(.semibold))
                                        .lineLimit(1)
                                }
                                .padding(.horizontal, 12)
                                .padding(.vertical, isCompact ? 4 : 6)
                                .background(Color("LinkSecondaryContainer"))
                                .foregroundStyle(Color("LinkOnSurface"))
                                .clipShape(Capsule())
                            }
                            .buttonStyle(.plain)
                        } else {
                            Text(" ")
                                .font(.caption)
                        }
                    }
                    .padding(.horizontal, 16)

                    // 3x4 Keypad Grid
                    VStack(spacing: rowSpacing) {
                        ForEach(keys, id: \.first!.digit) { row in
                            HStack(spacing: colSpacing) {
                                ForEach(row, id: \.digit) { item in
                                    Button {
                                        appState.dialInput.append(item.digit)
                                        appState.playKeypadToneIfEnabled(for: item.digit)
                                    } label: {
                                        VStack(spacing: 1) {
                                            Text(item.digit)
                                                .font(.system(size: isCompact ? 22 : 26, weight: .semibold))
                                                .foregroundStyle(Color("LinkOnSurface"))
                                            if !item.letters.isEmpty {
                                                Text(item.letters)
                                                    .font(.system(size: isCompact ? 9 : 10, weight: .medium))
                                                    .tracking(1.1)
                                                    .foregroundStyle(Color("LinkOnSurfaceVariant"))
                                            } else {
                                                Text(" ")
                                                    .font(.system(size: isCompact ? 9 : 10))
                                            }
                                        }
                                        .frame(width: keyWidth, height: keyHeight)
                                        .background(Color("LinkSurfaceVariant").opacity(0.85))
                                        .clipShape(RoundedRectangle(cornerRadius: keyCorner, style: .continuous))
                                    }
                                    .buttonStyle(.plain)
                                    .simultaneousGesture(
                                        LongPressGesture(minimumDuration: 0.45).onEnded { _ in
                                            if item.digit == "0" {
                                                if appState.dialInput.hasSuffix("0") {
                                                    appState.dialInput.removeLast()
                                                }
                                                appState.dialInput.append("+")
                                            }
                                        }
                                    )
                                }
                            }
                        }
                    }

                    Spacer(minLength: isCompact ? 4 : 8)

                    // Call & Backspace Row
                    HStack(spacing: isCompact ? 28 : 36) {
                        Button {
                            if !appState.lastDialedNumber.isEmpty {
                                appState.dialInput = appState.lastDialedNumber
                            }
                        } label: {
                            Image(systemName: "clock.arrow.circlepath")
                                .font(.title3.weight(.semibold))
                                .foregroundStyle(appState.lastDialedNumber.isEmpty ? Color("LinkOnSurfaceVariant").opacity(0.35) : Color("LinkOnSurface"))
                                .frame(width: sideButtonSize, height: sideButtonSize)
                                .background(Color("LinkSecondaryContainer"))
                                .clipShape(Circle())
                        }
                        .disabled(appState.lastDialedNumber.isEmpty)

                        Button {
                            if appState.dialInput.isEmpty && !appState.lastDialedNumber.isEmpty {
                                appState.dialInput = appState.lastDialedNumber
                            } else if !appState.dialInput.isEmpty {
                                appState.placeCall(rawInput: appState.dialInput)
                            }
                        } label: {
                            Image(systemName: "phone.fill")
                                .font(.title2.weight(.semibold))
                                .foregroundStyle(Color("LinkOnPrimary"))
                                .frame(width: callButtonSize, height: callButtonSize)
                                .background(Color("LinkPrimary"))
                                .clipShape(Circle())
                                .shadow(color: Color("LinkPrimary").opacity(0.35), radius: 8, y: 4)
                        }

                        Button {
                            if !appState.dialInput.isEmpty {
                                appState.dialInput.removeLast()
                            }
                        } label: {
                            Image(systemName: "delete.left.fill")
                                .font(.title3)
                                .foregroundStyle(appState.dialInput.isEmpty ? Color("LinkOnSurfaceVariant").opacity(0.35) : Color("LinkOnSurface"))
                                .frame(width: sideButtonSize, height: sideButtonSize)
                        }
                        .simultaneousGesture(
                            LongPressGesture(minimumDuration: 0.45).onEnded { _ in
                                appState.dialInput = ""
                            }
                        )
                        .disabled(appState.dialInput.isEmpty)
                    }
                    .padding(.bottom, isCompact ? 8 : 12)
                }
            }
        }
    }

    private func pasteFromClipboard() {
        guard let raw = UIPasteboard.general.string else { return }
        let cleaned = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !cleaned.isEmpty else { return }
        appState.dialInput = cleaned
    }
}

struct RegistrationStatusBar: View {
    @EnvironmentObject var appState: LinkGoViewModel
    var selectedTab: Binding<Int>? = nil

    var body: some View {
        let availability = appState.callAvailabilityStatus
        VStack(alignment: .leading, spacing: 8) {
            HStack(spacing: 10) {
                Circle()
                    .fill(statusColor)
                    .frame(width: 10, height: 10)

                VStack(alignment: .leading, spacing: 1) {
                    Text(primaryTitle)
                        .font(.subheadline.weight(.semibold))
                        .foregroundStyle(Color("LinkOnSurface"))
                        .lineLimit(1)
                    if selectedTab != nil && appState.accounts.isEmpty && !appState.accountLoadFailed {
                        Text("For Link Solutions customers only")
                            .font(.caption)
                            .foregroundStyle(Color("LinkOnSurfaceVariant"))
                            .fixedSize(horizontal: false, vertical: true)
                    } else {
                        Text(appState.registrationState.displayStatus(vendor: appState.isVendorUnlocked))
                            .font(.caption)
                            .foregroundStyle(Color("LinkOnSurfaceVariant"))
                            .lineLimit(1)
                    }
                }
                .contentShape(Rectangle())
                .onTapGesture {
                    selectedTab?.wrappedValue = 3
                }

                Spacer()

                if appState.registrationState.canRetry {
                    Button("Retry") {
                        appState.registerActiveAccount()
                    }
                    .font(.caption.weight(.bold))
                    .buttonStyle(.bordered)
                    .tint(Color("LinkPrimary"))
                } else if case .registered(_, _, _, let transport, _) = appState.registrationState {
                    Text((appState.isVendorUnlocked && appState.showTroubleshootingInfo) ? transport.rawValue : "READY")
                        .font(.caption2.weight(.bold))
                        .padding(.horizontal, 8)
                        .padding(.vertical, 3)
                        .background(Color("LinkPrimaryContainer"))
                        .foregroundStyle(Color("LinkOnPrimaryContainer"))
                        .clipShape(Capsule())
                }
            }

            Divider()
                .overlay(Color("LinkOutline").opacity(0.6))

            // Quick DND & Call Availability Controls (mirrors Android SipStatusBanner)
            HStack(spacing: 8) {
                Button {
                    appState.toggleQuickDnd()
                } label: {
                    let dndOn = appState.callAvailabilitySettings.manualDndEnabled
                    Label(dndOn ? "DND On" : "DND", systemImage: dndOn ? "moon.fill" : "moon")
                        .font(.caption.weight(.bold))
                        .padding(.horizontal, 10)
                        .padding(.vertical, 5)
                        .background(dndOn ? Color("LinkTertiary") : Color("LinkSurfaceVariant"))
                        .foregroundStyle(dndOn ? .white : Color("LinkOnSurface"))
                        .clipShape(Capsule())
                }
                .buttonStyle(.plain)

                Button {
                    appState.showCallAvailabilitySheet = true
                } label: {
                    Label("Other Options", systemImage: "calendar.badge.clock")
                        .font(.caption.weight(.semibold))
                        .padding(.horizontal, 10)
                        .padding(.vertical, 5)
                        .background(Color("LinkPrimary").opacity(0.14))
                        .foregroundStyle(Color("LinkPrimary"))
                        .clipShape(Capsule())
                }
                .buttonStyle(.plain)

                Spacer()

                if availability.effectiveMode != .acceptCalls {
                    Text(availability.effectiveMode.shortLabel)
                        .font(.caption2.weight(.heavy))
                        .padding(.horizontal, 8)
                        .padding(.vertical, 3)
                        .background(availability.effectiveMode == .sendToVoicemail ? Color("LinkError").opacity(0.18) : Color("LinkTertiary").opacity(0.2))
                        .foregroundStyle(availability.effectiveMode == .sendToVoicemail ? Color("LinkError") : Color("LinkTertiary"))
                        .clipShape(Capsule())
                }
            }

            if availability.effectiveMode != .acceptCalls {
                Text(availability.headline)
                    .font(.caption2.weight(.medium))
                    .foregroundStyle(availability.effectiveMode == .sendToVoicemail ? Color("LinkError") : Color("LinkTertiary"))
                    .lineLimit(1)
            }
        }
        .padding(.horizontal, 14)
        .padding(.vertical, 10)
        .background(Color("LinkSurface"))
        .overlay(
            RoundedRectangle(cornerRadius: 16, style: .continuous)
                .stroke(Color("LinkOutline"), lineWidth: 1)
        )
        .clipShape(RoundedRectangle(cornerRadius: 16, style: .continuous))
    }

    private var primaryTitle: String {
        appState.activeAccount?.displayName(vendor: appState.isVendorUnlocked) ?? "No SIP Account — Tap to Configure"
    }

    private var statusColor: Color {
        switch appState.registrationState {
        case .registered: return Color("StatusReadyGreen")
        case .registering: return Color("LinkTertiary")
        case .error: return Color("LinkError")
        case .noAccount, .unregistered: return Color("LinkError")
        }
    }
}
