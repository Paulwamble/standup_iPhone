//
//  ContentView.swift
//  standup_iPhone
//
//  Stand-up reminders with a choosable start time, end time,
//  reminder period and activity length, plus a check of whether you stood up.
//

import SwiftUI

struct ContentView: View {
    @AppStorage("enabled") private var enabled = false
    @AppStorage("weekdaysOnly") private var weekdaysOnly = true
    @AppStorage("startMinutes") private var startMinutes = 9 * 60
    @AppStorage("endMinutes") private var endMinutes = 16 * 60
    @AppStorage("interval") private var interval = 40
    @AppStorage("activityMinutes") private var activityMinutes = 2
    @AppStorage("sensing") private var sensing = false
    @State private var denied = false
    @State private var nextReminder: Date?
    @State private var pending: Task<Void, Never>?
    @StateObject private var tracker = StandTracker()
    @Environment(\.scenePhase) private var scenePhase

    private var settings: ReminderSettings {
        ReminderSettings(startMinutes: startMinutes, endMinutes: endMinutes, interval: interval,
                         activityMinutes: activityMinutes, weekdaysOnly: weekdaysOnly)
    }

    var body: some View {
        NavigationStack {
            Form {
                Section {
                    Toggle("Stand-up reminders", isOn: $enabled)
                }

                todaySection

                Section {
                    DatePicker("Start", selection: timeBinding($startMinutes), displayedComponents: .hourAndMinute)
                    DatePicker("End", selection: timeBinding($endMinutes), displayedComponents: .hourAndMinute)
                    Stepper("Every \(interval) minutes", value: $interval, in: 5...240, step: 5)
                    Toggle("Weekdays only", isOn: $weekdaysOnly)
                } header: {
                    Text("Schedule")
                } footer: {
                    Text(summary)
                }

                Section {
                    Stepper("Move for \(activityMinutes) minute\(activityMinutes == 1 ? "" : "s")",
                            value: $activityMinutes, in: 1...30)
                    Button("Test buzz (dit-DAAH-dit)") { Buzz.ditDaahDit() }
                } header: {
                    Text("Activity")
                } footer: {
                    Text("Keep the app open to feel dit-DAAH-dit; when it's closed, iPhone uses its standard buzz.")
                }

                if denied {
                    Text("Notifications are turned off. Enable them in Settings > Stand Up.")
                        .foregroundStyle(.red)
                }
            }
            .navigationTitle("Stand Up")
            .refreshable {
                await Scheduler.update()
                await refreshStands()
            }
            .task {
                // While the app is open, look every 30 seconds so the countdown
                // restarts and "Excellent Stand!" comes quickly.
                while !Task.isCancelled {
                    await Scheduler.update()
                    await refreshStands()
                    await StandCelebrator.check()
                    try? await Task.sleep(for: .seconds(30))
                }
            }
            .onChange(of: enabled) { _, _ in apply() }
            .onChange(of: weekdaysOnly) { _, _ in apply() }
            .onChange(of: startMinutes) { _, _ in apply() }
            .onChange(of: endMinutes) { _, _ in apply() }
            .onChange(of: interval) { _, _ in apply() }
            .onChange(of: activityMinutes) { _, _ in apply() }
            .onChange(of: scenePhase) { _, phase in
                if phase == .active {
                    apply()
                    Task { await refreshStands() }
                }
            }
        }
    }

    // MARK: - Did I stand?

    @ViewBuilder
    private var todaySection: some View {
        Section {
            if !tracker.available {
                Text("Health data isn't available on this device.")
                    .foregroundStyle(.secondary)
            } else if !sensing {
                Button("Turn on stand sensing") {
                    Task {
                        await tracker.requestAccess()
                        sensing = true
                        StandCelebrator.start()
                        apply()   // switch to counting from when you were last up
                    }
                }
            } else {
                if tracker.checks.isEmpty {
                    Text("No reminders yet today.")
                        .foregroundStyle(.secondary)
                }
                ForEach(tracker.checks) { check in
                    StandRow(check: check)
                }
                if enabled, let nextReminder, Calendar.current.isDateInToday(nextReminder) {
                    LabeledContent("Next reminder", value: nextReminder.formatted(date: .omitted, time: .shortened))
                }
            }
        } header: {
            Text(todayHeader)
        } footer: {
            Text(sensing
                 ? "Counts as standing if you took \(StandTracker.stepsNeeded)+ steps, or Apple Watch logged stand time, during the activity. Pull down to refresh. If every reminder shows as missed, check Settings > Health > Data Access & Devices > Stand Up."
                 : "Checks whether you got up after each reminder, using steps from your iPhone and stand time from Apple Watch in the Health app.")
        }
    }

    private var todayHeader: String {
        let decided = tracker.checks.filter { $0.result != .checking }
        guard sensing, !decided.isEmpty else { return "Today" }
        let stood = decided.filter { $0.result == .stood }.count
        return "Today: stood \(stood) of \(decided.count)"
    }

    private func refreshStands() async {
        nextReminder = ReminderLog.upcoming().first
        guard sensing else { return }
        await tracker.refresh(settings)
    }

    // MARK: - Helpers

    private var summary: String {
        guard endMinutes > startMinutes else { return "End time must be after start time." }
        let t = settings.times
        guard let first = t.first, let last = t.last else {
            return "No reminders fit between the start and end time. Shorten the period or widen the hours."
        }
        var text = sensing
            ? "Reminds you once you've gone \(interval) minutes without getting up, and again every \(interval) minutes until you do. The earliest is \(clock(first))."
            : "\(t.count) reminder\(t.count == 1 ? "" : "s") a day, from \(clock(first)) to \(clock(last))."
        if !Scheduler.usesRepeating(settings, sensing: sensing) {
            let days = max(1, Scheduler.maxPending / t.count)
            let unit = weekdaysOnly ? "weekday" : "day"
            text += " iPhone can't repeat these on its own, so open the app at least every \(days) \(unit)\(days == 1 ? "" : "s") to keep them coming."
        }
        return text
    }

    private func clock(_ minutes: Int) -> String {
        let date = Calendar.current.date(bySettingHour: minutes / 60, minute: minutes % 60, second: 0, of: Date()) ?? Date()
        return date.formatted(date: .omitted, time: .shortened)
    }

    /// Lets a time picker edit a "minutes after midnight" value.
    private func timeBinding(_ minutes: Binding<Int>) -> Binding<Date> {
        Binding(
            get: {
                Calendar.current.date(bySettingHour: minutes.wrappedValue / 60,
                                      minute: minutes.wrappedValue % 60, second: 0, of: Date()) ?? Date()
            },
            set: { date in
                let c = Calendar.current.dateComponents([.hour, .minute], from: date)
                minutes.wrappedValue = (c.hour ?? 0) * 60 + (c.minute ?? 0)
            })
    }

    /// Reschedules after settings settle (waits briefly so stepper taps don't pile up).
    private func apply() {
        pending?.cancel()
        let s = settings
        let on = enabled
        let sense = sensing
        pending = Task {
            try? await Task.sleep(for: .milliseconds(400))
            guard !Task.isCancelled else { return }
            if on {
                denied = !(await Scheduler.schedule(s, sensing: sense))
                if denied { enabled = false }
            } else {
                Scheduler.cancel()
            }
            await refreshStands()
        }
    }
}

#Preview {
    ContentView()
}
