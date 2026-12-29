import SwiftUI

struct RecentsView: View {
    @EnvironmentObject var appState: LinkGoViewModel
    @State private var contactToSaveFromRecent: RecentCallItem? = nil

    private static let dateFormatter: DateFormatter = {
        let df = DateFormatter()
        df.dateFormat = "MMM d, HH:mm"
        return df
    }()

    var body: some View {
        NavigationStack {
            Group {
                if appState.recents.isEmpty {
                    ContentUnavailableView(
                        "No Recent Calls",
                        systemImage: "clock.arrow.circlepath",
                        description: Text("Your outgoing, incoming, and missed Link*Go* SIP calls will appear here.")
                    )
                } else {
                    List {
                        ForEach(appState.recents) { item in
                            let isAlreadyContact = appState.resolveContactName(for: item.remoteNumber) != nil

                            HStack(spacing: 12) {
                                Image(systemName: iconName(for: item))
                                    .font(.title3)
                                    .foregroundStyle(iconColor(for: item))
                                    .frame(width: 28)

                                VStack(alignment: .leading, spacing: 3) {
                                    Text(item.displayName)
                                        .font(.body.weight(.semibold))
                                        .foregroundStyle(item.direction == .missed || item.outcome == .failed ? .red : .primary)

                                    HStack(spacing: 6) {
                                        Text(item.remoteNumber)
                                            .font(.caption)
                                            .foregroundStyle(.secondary)
                                        if item.outcome != .connected {
                                            Text("· \(item.outcome.shortLabel)")
                                                .font(.caption2.weight(.semibold))
                                                .foregroundStyle(item.outcome == .failed ? .red : .secondary)
                                        }
                                        if appState.showTroubleshootingInfo && !item.codecUsed.isEmpty {
                                            Text(item.codecUsed)
                                                .font(.caption2.weight(.bold))
                                                .padding(.horizontal, 6)
                                                .padding(.vertical, 1)
                                                .background(Color("LinkPrimary").opacity(0.14))
                                                .foregroundStyle(Color("LinkPrimary"))
                                                .clipShape(Capsule())
                                        }
                                    }
                                }

                                Spacer()

                                VStack(alignment: .trailing, spacing: 2) {
                                    Text(Self.dateFormatter.string(from: item.timestamp))
                                        .font(.caption)
                                        .foregroundStyle(.secondary)
                                    if item.durationSec > 0 {
                                        Text(formatDuration(item.durationSec))
                                            .font(.caption2.monospacedDigit())
                                            .foregroundStyle(.tertiary)
                                    }
                                }

                                if !isAlreadyContact && !item.remoteNumber.isEmpty {
                                    Button {
                                        contactToSaveFromRecent = item
                                    } label: {
                                        Image(systemName: "person.badge.plus")
                                            .font(.subheadline)
                                            .foregroundStyle(Color("LinkPrimary"))
                                            .padding(6)
                                    }
                                    .buttonStyle(.plain)
                                }

                                Button {
                                    appState.placeCall(rawInput: item.remoteNumber)
                                } label: {
                                    Image(systemName: "phone.fill")
                                        .foregroundStyle(Color("CallAcceptGreen"))
                                        .padding(8)
                                        .background(Color("CallAcceptGreen").opacity(0.14))
                                        .clipShape(Circle())
                                }
                                .buttonStyle(.plain)
                            }
                            .padding(.vertical, 2)
                            .swipeActions(edge: .trailing) {
                                Button(role: .destructive) {
                                    appState.deleteRecent(id: item.id)
                                } label: {
                                    Label("Delete", systemImage: "trash")
                                }
                            }
                        }
                    }
                    .listStyle(.insetGrouped)
                }
            }
            .navigationTitle("Recents")
            .toolbar {
                if !appState.recents.isEmpty {
                    ToolbarItem(placement: .topBarTrailing) {
                        Button("Clear", role: .destructive) {
                            appState.clearRecents()
                        }
                    }
                }
            }
            .sheet(item: $contactToSaveFromRecent) { item in
                ContactEditorSheet(
                    existing: nil,
                    prefillNumber: item.remoteNumber,
                    prefillName: item.displayName == item.remoteNumber ? "" : item.displayName
                ) { saved in
                    appState.upsertContact(saved)
                    appState.showBanner("Saved \(saved.name) to Contacts")
                }
            }
        }
    }

    private func iconName(for item: RecentCallItem) -> String {
        if item.outcome == .failed {
            return "exclamationmark.circle.fill"
        }
        switch item.direction {
        case .outbound: return "phone.arrow.up.right.fill"
        case .inbound: return "phone.arrow.down.left.fill"
        case .missed: return "phone.down.fill"
        }
    }

    private func iconColor(for item: RecentCallItem) -> Color {
        if item.outcome == .failed { return .red }
        switch item.direction {
        case .outbound: return Color("LinkPrimary")
        case .inbound: return Color("CallAcceptGreen")
        case .missed: return .red
        }
    }

    private func formatDuration(_ seconds: Int) -> String {
        let m = seconds / 60
        let s = seconds % 60
        return String(format: "%d:%02d", m, s)
    }
}
