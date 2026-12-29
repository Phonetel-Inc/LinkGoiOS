import SwiftUI

struct LinkGoLicenseView: View {
    private var sourceURL: URL? {
        let releases = URL(string: "https://github.com/Phonetel-Inc/LinkGoiOS/releases")
        guard let version = Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String,
              let build = Bundle.main.object(forInfoDictionaryKey: "CFBundleVersion") as? String else { return releases }
        return releases?.appendingPathComponent("tag").appendingPathComponent("v\(version)-\(build)")
    }

    var body: some View {
        List {
            Section("Link*Go* Voice") {
                Text("Copyright © 2026 Phonetel, Inc. and contributors")
                Text("You may use, modify and redistribute Link*Go* Voice under the GNU Affero General Public License version 3. It is provided without warranty, to the extent permitted by law.")
                if let sourceURL {
                    Link("Download Source Code and Notices", destination: sourceURL)
                }
                Text("The download includes the app source, SDK source and build instructions for this release. You can also request a copy from support at no charge.")
                Text("A Link Solutions customer account is required for the calling service. Your software license allows you to share and modify the app.")
                if let mail = URL(string: "mailto:" + DiagnosticCaptureManager.supportEmail + "?subject=LinkGo%20Voice%20source%20code") {
                    Link("Request Source Code", destination: mail)
                }
                NavigationLink("GNU AGPL version 3") {
                    LicenseDocument(resource: "AGPL-3.0", title: "GNU AGPL version 3")
                }
            }
            Section("Linphone SDK 5.5.49") {
                Text("Linphone SDK is provided by Belledonne Communications SARL and contributors under GNU AGPL version 3. Its dependencies retain their respective licenses.")
                NavigationLink("Third-Party Notices") {
                    LicenseDocument(resource: "LinphoneNotices", title: "Third-Party Notices")
                }
            }
        }
        .navigationTitle("Source Code & Licenses")
        .navigationBarTitleDisplayMode(.inline)
    }
}

private struct LicenseDocument: View {
    let resource: String
    let title: String
    @State private var sections: [String] = []

    var body: some View {
        ScrollView {
            LazyVStack(alignment: .leading, spacing: 14) {
                ForEach(sections.indices, id: \.self) { index in
                    Text(verbatim: sections[index])
                        .font(.footnote)
                        .textSelection(.enabled)
                }
            }
            .padding()
        }
        .navigationTitle(title)
        .navigationBarTitleDisplayMode(.inline)
        .task {
            guard let url = Bundle.main.url(forResource: resource, withExtension: "txt"),
                  let content = try? String(contentsOf: url, encoding: .utf8) else {
                sections = ["Please contact support for a copy of this document."]
                return
            }
            sections = content.components(separatedBy: "\n\n").filter { !$0.isEmpty }
        }
    }
}

struct LinkGoPrivacyView: View {
    var body: some View {
        List {
            Section {
                if let privacy = URL(string: "https://www.connectedlink.net/linkgo-policy") {
                    Link(destination: privacy) {
                        Label("Privacy Policy & Service Terms", systemImage: "hand.raised")
                    }
                }
                if let support = URL(string: "https://support.connectedlink.net/support/home") {
                    Link(destination: support) {
                        Label("Support Center", systemImage: "questionmark.circle")
                    }
                }
            }
            Section("How Link*Go* uses your data") {
                Text("Link*Go* Voice connects your phone to your organization’s phone system. Your administrator can explain your organization’s call routing, billing and recording policies.")
                Text("The app stores your password in the iOS Keychain. It saves account settings, imported contacts, call history and preferences on this device.")
            }
            Section("Managed calling") {
                Text("When you connect a managed line, Link*Go* sends the server address, port, extension, login and password to ConnectedLink over HTTPS. The gateway retains the login to keep the line registered and routes calls and audio to your phone system.")
                Text("The gateway stores a device token for incoming calls. It uses Apple’s push service to wake the app and may include caller information. Direct accounts use your configured provider instead.")
            }
            Section("Permissions and sharing") {
                Text("The microphone carries your voice during calls. Camera access lets you scan setup codes. Contacts access lets you choose contacts to import. You can change these permissions in iPhone or iPad Settings.")
                Text("An account QR code may contain your password. Only share it with someone authorized to use your line.")
                Text("If you approve support recording, it can include this call and later calls until you stop it. The report may contain audio, caller details, phone numbers, network details and logs. Obtain everyone’s permission before recording. You decide whether to send the report and who receives it.")
            }
            Section("Managing your information") {
                Text("Deleting the app or its local account leaves your managed line on the gateway. Ask your administrator to deactivate it. Contact support to request access, correction or deletion of your data.")
                if let address = URL(string: "mailto:" + DiagnosticCaptureManager.supportEmail) {
                    Link(destination: address) {
                        Label(DiagnosticCaptureManager.supportEmail, systemImage: "envelope")
                    }
                }
            }
        }
        .navigationTitle("Privacy & Support")
        .navigationBarTitleDisplayMode(.inline)
    }
}
