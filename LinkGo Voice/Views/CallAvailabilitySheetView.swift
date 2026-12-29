import SwiftUI

struct CallAvailabilitySheetView: View {
    @EnvironmentObject var appState: LinkGoViewModel
    @Environment(\.dismiss) private var dismiss

    @State private var timedMode: TimedAvailabilityMode = .appDnd
    @State private var customHours: Int = 1
    @State private var customMinutes: Int = 0
    @State private var editingRule: CallScheduleRule? = nil
    @State private var showNewRuleSheet: Bool = false

    private let quickDurations: [(label: String, minutes: Int)] = [
        ("30m", 30),
        ("1h", 60),
        ("2h", 120),
        ("4h", 240),
        ("8h", 480)
    ]

    var body: some View {
        NavigationStack {
            List {
                statusSection
                manualOverrideSection
                timedSection
                schedulesSection
            }
            .navigationTitle("Call Availability")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .confirmationAction) {
                    Button("Done") { dismiss() }
                }
            }
            .sheet(isPresented: $showNewRuleSheet) {
                ScheduleRuleEditorSheet(existing: nil) { rule in
                    appState.upsertScheduleRule(rule)
                }
            }
            .sheet(item: $editingRule) { rule in
                ScheduleRuleEditorSheet(existing: rule) { updated in
                    appState.upsertScheduleRule(updated)
                }
            }
        }
    }

    private var statusSection: some View {
        let status = appState.callAvailabilityStatus
        return Section {
            VStack(alignment: .leading, spacing: 6) {
                HStack(spacing: 8) {
                    Image(systemName: iconName(for: status.effectiveMode))
                        .foregroundStyle(color(for: status.effectiveMode))
                    Text(status.headline)
                        .font(.headline)
                        .foregroundStyle(color(for: status.effectiveMode))
                }
                Text(status.detail)
                    .font(.caption)
                    .foregroundStyle(.secondary)

                if status.isManualOverride || status.isTimedOverride {
                    Button(role: .destructive) {
                        appState.clearAllAvailabilityOverrides()
                    } label: {
                        Label("Clear Active Override", systemImage: "xmark.circle")
                            .font(.subheadline.weight(.semibold))
                    }
                    .padding(.top, 4)
                }
            }
            .padding(.vertical, 4)
        } header: {
            Text("Current Status")
        }
    }

    private var manualOverrideSection: some View {
        Section {
            Toggle(isOn: Binding(
                get: { appState.callAvailabilitySettings.manualDndEnabled },
                set: { appState.setManualDnd($0) }
            )) {
                VStack(alignment: .leading, spacing: 2) {
                    Text("Do Not Disturb (App Only)")
                        .font(.subheadline.weight(.semibold))
                    Text("Silences Link*Go* Voice on this iPhone. Your desk phone and other extensions still ring normally.")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
            }
            .tint(Color("LinkTertiary"))

            Toggle(isOn: Binding(
                get: { appState.callAvailabilitySettings.manualSendToVoicemailEnabled },
                set: { appState.setManualSendToVoicemail($0) }
            )) {
                VStack(alignment: .leading, spacing: 2) {
                    Text("Send Calls to Voicemail")
                        .font(.subheadline.weight(.semibold))
                    Text("Immediately rejects calls with SIP 486 Busy Here so your PBX sends callers straight to voicemail (affects whole extension).")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
            }
            .tint(.red)
        } header: {
            Text("Manual Overrides")
        }
    }

    private var timedSection: some View {
        Section {
            Picker("Timed Action", selection: $timedMode) {
                ForEach(TimedAvailabilityMode.allCases) { mode in
                    Text(mode.label).tag(mode)
                }
            }
            .pickerStyle(.segmented)

            ScrollView(.horizontal, showsIndicators: false) {
                HStack(spacing: 8) {
                    ForEach(quickDurations, id: \.minutes) { preset in
                        Button {
                            appState.startTimedAvailability(mode: timedMode, durationMinutes: preset.minutes)
                        } label: {
                            Text(preset.label)
                                .font(.subheadline.weight(.semibold))
                                .padding(.horizontal, 14)
                                .padding(.vertical, 8)
                                .background(Color("LinkPrimary").opacity(0.14))
                                .foregroundStyle(Color("LinkPrimary"))
                                .clipShape(Capsule())
                        }
                        .buttonStyle(.plain)
                    }
                }
                .padding(.vertical, 4)
            }

            HStack {
                Stepper("\(customHours)h", value: $customHours, in: 0...23)
                    .fixedSize()
                Stepper("\(customMinutes)m", value: $customMinutes, in: 0...55, step: 5)
                    .fixedSize()
                Spacer()
                Button("Set") {
                    let total = customHours * 60 + customMinutes
                    if total > 0 {
                        appState.startTimedAvailability(mode: timedMode, durationMinutes: total)
                    }
                }
                .buttonStyle(.borderedProminent)
                .tint(Color("LinkPrimary"))
                .disabled(customHours == 0 && customMinutes == 0)
            }

            if appState.callAvailabilityStatus.isTimedOverride {
                Button(role: .destructive) {
                    appState.clearTimedAvailability()
                } label: {
                    Label("Cancel Timed Period", systemImage: "timer")
                }
            }
        } header: {
            Text("Timed Period")
        } footer: {
            Text("Automatically returns to your normal schedule when the timer expires.")
        }
    }

    private var schedulesSection: some View {
        Section {
            Picker("Outside Work-Hours Schedule", selection: $appState.callAvailabilitySettings.offScheduleMode) {
                ForEach(CallHandlingMode.allCases) { mode in
                    Text(mode.label).tag(mode)
                }
            }

            if appState.callAvailabilitySettings.schedules.isEmpty {
                Text("No schedules configured. Add work hours, lunch breaks, or biweekly on-call shifts.")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            } else {
                ForEach(appState.callAvailabilitySettings.schedules) { rule in
                    HStack(spacing: 12) {
                        VStack(alignment: .leading, spacing: 3) {
                            HStack(spacing: 6) {
                                Text(rule.name)
                                    .font(.subheadline.weight(.semibold))
                                Text(rule.action.label)
                                    .font(.caption2.weight(.bold))
                                    .padding(.horizontal, 6)
                                    .padding(.vertical, 2)
                                    .background(color(for: rule.action.handlingMode).opacity(0.16))
                                    .foregroundStyle(color(for: rule.action.handlingMode))
                                    .clipShape(Capsule())
                            }
                            Text(CallAvailabilityEvaluator.formatScheduleWindow(rule))
                                .font(.caption)
                                .foregroundStyle(.secondary)
                        }
                        Spacer()
                        Toggle("", isOn: Binding(
                            get: { rule.enabled },
                            set: { _ in appState.toggleScheduleRule(id: rule.id) }
                        ))
                        .labelsHidden()
                    }
                    .contentShape(Rectangle())
                    .onTapGesture {
                        editingRule = rule
                    }
                    .swipeActions(edge: .trailing) {
                        Button(role: .destructive) {
                            appState.deleteScheduleRule(id: rule.id)
                        } label: {
                            Label("Delete", systemImage: "trash")
                        }
                    }
                }
            }

            Button {
                showNewRuleSheet = true
            } label: {
                Label("Add Schedule Rule", systemImage: "plus.circle.fill")
                    .foregroundStyle(Color("LinkPrimary"))
            }
        } header: {
            Text("Schedules")
        } footer: {
            Text("If you add one or more \"Receive Calls\" schedules, calls outside those windows use your off-schedule fallback above.")
        }
    }

    private func iconName(for mode: CallHandlingMode) -> String {
        switch mode {
        case .acceptCalls: return "phone.badge.checkmark"
        case .appDnd: return "moon.fill"
        case .sendToVoicemail: return "recordingtape"
        }
    }

    private func color(for mode: CallHandlingMode) -> Color {
        switch mode {
        case .acceptCalls: return Color("StatusReadyGreen")
        case .appDnd: return Color("LinkTertiary")
        case .sendToVoicemail: return .red
        }
    }
}

private struct ScheduleRuleEditorSheet: View {
    let existing: CallScheduleRule?
    let onSave: (CallScheduleRule) -> Void

    @Environment(\.dismiss) private var dismiss

    @State private var name: String = ""
    @State private var action: ScheduleAction = .acceptCalls
    @State private var recurrence: ScheduleRecurrence = .weekly
    @State private var selectedDays: Set<Int> = [1, 2, 3, 4, 5]
    @State private var startDate: Date = Calendar.current.date(bySettingHour: 9, minute: 0, second: 0, of: Date()) ?? Date()
    @State private var endDate: Date = Calendar.current.date(bySettingHour: 17, minute: 0, second: 0, of: Date()) ?? Date()
    @State private var referenceDate: Date = Date()

    private let dayItems: [(iso: Int, label: String)] = [
        (1, "M"), (2, "T"), (3, "W"), (4, "T"), (5, "F"), (6, "S"), (7, "S")
    ]

    var body: some View {
        NavigationStack {
            Form {
                Section("Rule Details") {
                    TextField("Rule Name (e.g. Work Hours)", text: $name)
                    Picker("Action", selection: $action) {
                        ForEach(ScheduleAction.allCases) { item in
                            Text(item.label).tag(item)
                        }
                    }
                    Picker("Recurrence", selection: $recurrence) {
                        ForEach(ScheduleRecurrence.allCases) { item in
                            Text(item.label).tag(item)
                        }
                    }
                }

                if recurrence == .specificDate {
                    Section("Date") {
                        DatePicker("Date", selection: $referenceDate, displayedComponents: .date)
                    }
                } else {
                    Section("Days of Week") {
                        HStack(spacing: 8) {
                            ForEach(dayItems, id: \.iso) { item in
                                let isOn = selectedDays.contains(item.iso)
                                Button {
                                    if isOn {
                                        selectedDays.remove(item.iso)
                                    } else {
                                        selectedDays.insert(item.iso)
                                    }
                                } label: {
                                    Text(item.label)
                                        .font(.subheadline.weight(.bold))
                                        .frame(width: 36, height: 36)
                                        .background(isOn ? Color("LinkPrimary") : Color(.secondarySystemFill))
                                        .foregroundStyle(isOn ? .white : .primary)
                                        .clipShape(Circle())
                                }
                                .buttonStyle(.plain)
                            }
                        }
                        .frame(maxWidth: .infinity, alignment: .center)

                        if recurrence == .biweekly {
                            DatePicker("Active Week Anchor", selection: $referenceDate, displayedComponents: .date)
                        }
                    }
                }

                Section("Time Window") {
                    DatePicker("Start Time", selection: $startDate, displayedComponents: .hourAndMinute)
                    DatePicker("End Time", selection: $endDate, displayedComponents: .hourAndMinute)
                    Text("If End Time is earlier than Start Time, the window spans overnight into the next morning.")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
            }
            .navigationTitle(existing == nil ? "New Schedule" : "Edit Schedule")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("Cancel") { dismiss() }
                }
                ToolbarItem(placement: .confirmationAction) {
                    Button("Save") {
                        saveRule()
                        dismiss()
                    }
                    .disabled(recurrence != .specificDate && selectedDays.isEmpty)
                }
            }
            .onAppear {
                if let rule = existing {
                    name = rule.name
                    action = rule.action
                    recurrence = rule.recurrence
                    selectedDays = Set(rule.daysOfWeek)
                    startDate = dateFromMinutes(rule.startMinutes)
                    endDate = dateFromMinutes(rule.endMinutes)
                    if let iso = rule.recurrence == .specificDate ? rule.specificDateIso : rule.anchorDateIso,
                       let parsed = CallAvailabilityEvaluator.parseIsoDate(iso) {
                        referenceDate = parsed
                    }
                }
            }
        }
    }

    private func saveRule() {
        let cal = Calendar.current
        let startMin = cal.component(.hour, from: startDate) * 60 + cal.component(.minute, from: startDate)
        let endMin = cal.component(.hour, from: endDate) * 60 + cal.component(.minute, from: endDate)
        let trimmedName = name.trimmingCharacters(in: .whitespacesAndNewlines)
        let isoStr = CallAvailabilityEvaluator.isoDateString(from: referenceDate)

        let rule = CallScheduleRule(
            id: existing?.id ?? UUID(),
            name: trimmedName.isEmpty ? action.label : trimmedName,
            enabled: existing?.enabled ?? true,
            action: action,
            recurrence: recurrence,
            daysOfWeek: Array(selectedDays).sorted(),
            startMinutes: startMin,
            endMinutes: endMin,
            anchorDateIso: recurrence == .biweekly ? isoStr : nil,
            specificDateIso: recurrence == .specificDate ? isoStr : nil
        )
        onSave(rule)
    }

    private func dateFromMinutes(_ minutes: Int) -> Date {
        let h = max(0, min(23, minutes / 60))
        let m = max(0, min(59, minutes % 60))
        return Calendar.current.date(bySettingHour: h, minute: m, second: 0, of: Date()) ?? Date()
    }
}
