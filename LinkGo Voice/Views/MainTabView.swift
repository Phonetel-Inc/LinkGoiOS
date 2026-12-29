import SwiftUI
import MessageUI
import UIKit

struct MainTabView: View {
    @EnvironmentObject var appState: LinkGoViewModel
    @State private var selectedTab = 0
    @State private var showMailComposer = false
    @State private var showShareFallback = false
    @State private var pulseDot = false

    var body: some View {
        ZStack(alignment: .top) {
            VStack(spacing: 0) {
                LinkGoSharedTopBar()

                TabView(selection: $selectedTab) {
                    KeypadView(selectedTab: $selectedTab)
                        .background(Color("LinkBackground").ignoresSafeArea())
                        .tabItem {
                            Label("Keypad", systemImage: "circle.grid.3x3.fill")
                        }
                        .tag(0)

                    RecentsView()
                        .background(Color("LinkBackground").ignoresSafeArea())
                        .tabItem {
                            Label("Recents", systemImage: "clock.fill")
                        }
                        .tag(1)

                    ContactsView()
                        .background(Color("LinkBackground").ignoresSafeArea())
                        .tabItem {
                            Label("Contacts", systemImage: "person.2.fill")
                        }
                        .tag(2)

                    AccountsSettingsView()
                        .background(Color("LinkBackground").ignoresSafeArea())
                        .tabItem {
                            Label("Accounts", systemImage: "gearshape.fill")
                        }
                        .tag(3)
                }
                .tint(Color("LinkPrimary"))
            }
            .background(Color("LinkBackground").ignoresSafeArea())

            // Persistent live Diagnostic Capture Banner (mirrors Android DiagnosticCaptureBanner)
            if appState.isDiagnosticCapturing {
                diagnosticBanner
                    .transition(.move(edge: .top).combined(with: .opacity))
                    .zIndex(5)
            } else if let banner = appState.bannerMessage {
                HStack(spacing: 10) {
                    Image(systemName: "info.circle.fill")
                        .foregroundStyle(Color("LinkTertiary"))
                    Text(banner)
                        .font(.subheadline.weight(.medium))
                        .foregroundStyle(.white)
                        .lineLimit(2)
                    Spacer()
                    Button {
                        appState.bannerMessage = nil
                    } label: {
                        Image(systemName: "xmark")
                            .foregroundStyle(.white.opacity(0.85))
                    }
                }
                .padding(.horizontal, 14)
                .padding(.vertical, 10)
                .background(Color("BrandBackgroundDark"))
                .overlay(
                    RoundedRectangle(cornerRadius: 14, style: .continuous)
                        .stroke(Color("LinkPrimary"), lineWidth: 1)
                )
                .clipShape(RoundedRectangle(cornerRadius: 14, style: .continuous))
                .padding(.horizontal, 16)
                .padding(.top, 8)
                .shadow(radius: 6)
                .transition(.opacity)
                .zIndex(4)
            }
        }
        .sheet(item: $appState.pendingProvisioning) { account in
            ProvisioningReview(account: account)
        }
        .fullScreenCover(item: $appState.activeCall) { call in
            ActiveCallOverlayView(initialCall: call)
        }
        .sheet(isPresented: $appState.showCallAvailabilitySheet) {
            CallAvailabilitySheetView()
        }
        .onChange(of: appState.pendingDiagnosticBundle?.zipURL) { _, newUrl in
            guard newUrl != nil else { return }
            if MFMailComposeViewController.canSendMail() {
                showMailComposer = true
            } else {
                showShareFallback = true
            }
        }
        .sheet(isPresented: $showMailComposer, onDismiss: {
            appState.discardDiagnosticBundle()
        }) {
            if let bundle = appState.pendingDiagnosticBundle {
                DiagnosticMailComposer(bundle: bundle)
            }
        }
        .sheet(isPresented: $showShareFallback, onDismiss: {
            appState.discardDiagnosticBundle()
        }) {
            if let bundle = appState.pendingDiagnosticBundle {
                DiagnosticShareSheet(items: [
                    "LinkGo Voice Diagnostic Bundle for \(DiagnosticCaptureManager.supportEmail)",
                    bundle.zipURL
                ])
            }
        }
    }

    private var diagnosticBanner: some View {
        let stats = appState.diagnosticStats
        let elapsedFormatted = String(format: "%02d:%02d", stats.elapsedSeconds / 60, stats.elapsedSeconds % 60)

        return HStack(spacing: 10) {
            Circle()
                .fill(.white)
                .frame(width: 9, height: 9)
                .opacity(pulseDot ? 0.25 : 1.0)
                .animation(.easeInOut(duration: 0.8).repeatForever(autoreverses: true), value: pulseDot)
                .onAppear { pulseDot = true }

            VStack(alignment: .leading, spacing: 2) {
                Text("CALL RECORDING ON · \(elapsedFormatted)")
                    .font(.caption.weight(.heavy))
                    .foregroundStyle(.white)
                Text("\(stats.packetCount) SIP pkts · \(stats.audioClipCount) WAV · \(stats.errorCount) err · \(stats.networkEventCount) net")
                    .font(.caption2.monospacedDigit())
                    .foregroundStyle(.white.opacity(0.9))
            }

            Spacer()

            Button("STOP") {
                appState.stopDiagnosticCaptureAndPrepareEmail()
            }
            .font(.caption.weight(.heavy))
            .padding(.horizontal, 12)
            .padding(.vertical, 6)
            .background(.white)
            .foregroundStyle(.red)
            .clipShape(Capsule())
        }
        .padding(.horizontal, 14)
        .padding(.vertical, 10)
        .background(Color.red.opacity(0.94))
        .clipShape(RoundedRectangle(cornerRadius: 14, style: .continuous))
        .shadow(radius: 6)
        .padding(.horizontal, 12)
        .padding(.top, 4)
    }
}

private struct LinkGoSharedTopBar: View {
    var body: some View {
        HStack(spacing: 10) {
            if UIImage(named: "LinkGoFullLogo") != nil {
                Image("LinkGoFullLogo")
                    .resizable()
                    .scaledToFit()
                    .frame(height: 30)
            } else if UIImage(named: "LinkGoLogo") != nil {
                Image("LinkGoLogo")
                    .resizable()
                    .scaledToFit()
                    .frame(height: 28)
                Text("Link*Go* Voice")
                    .font(.headline.weight(.bold))
                    .foregroundStyle(Color("LinkOnSurface"))
            } else {
                LinkGoBrandHeader()
            }

            Spacer()
        }
        .padding(.horizontal, 16)
        .padding(.vertical, 8)
        .background(Color("LinkSurface"))
        .overlay(alignment: .bottom) {
            Divider()
                .overlay(Color("LinkOutline"))
        }
    }
}

struct DiagnosticMailComposer: UIViewControllerRepresentable {
    let bundle: DiagnosticBundleResult
    @Environment(\.dismiss) private var dismiss

    func makeCoordinator() -> Coordinator { Coordinator(self) }

    func makeUIViewController(context: Context) -> MFMailComposeViewController {
        let vc = MFMailComposeViewController()
        vc.mailComposeDelegate = context.coordinator
        vc.setToRecipients([DiagnosticCaptureManager.supportEmail])
        vc.setSubject("LinkGo Voice iOS Diagnostics — \(bundle.filename)")
        vc.setMessageBody(
            """
            Attached is a LinkGo Voice diagnostic capture bundle (\(bundle.filename)).

            Capture Summary:
            - SIP Packets Captured: \(bundle.packetCount)
            - Call Audio WAV Clips: \(bundle.audioClipCount)
            - Recorded Errors: \(bundle.errorCount)
            - Bundle Size: \(ByteCountFormatter.string(fromByteCount: Int64(bundle.fileSizeBytes), countStyle: .file))
            """,
            isHTML: false
        )
        if let data = try? Data(contentsOf: bundle.zipURL) {
            vc.addAttachmentData(data, mimeType: "application/zip", fileName: bundle.filename)
        }
        return vc
    }

    func updateUIViewController(_ uiViewController: MFMailComposeViewController, context: Context) {}

    final class Coordinator: NSObject, MFMailComposeViewControllerDelegate {
        let parent: DiagnosticMailComposer
        init(_ parent: DiagnosticMailComposer) { self.parent = parent }
        func mailComposeController(_ controller: MFMailComposeViewController, didFinishWith result: MFMailComposeResult, error: Error?) {
            parent.dismiss()
        }
    }
}

struct DiagnosticShareSheet: UIViewControllerRepresentable {
    let items: [Any]

    func makeUIViewController(context: Context) -> UIActivityViewController {
        UIActivityViewController(activityItems: items, applicationActivities: nil)
    }

    func updateUIViewController(_ uiViewController: UIActivityViewController, context: Context) {}
}
