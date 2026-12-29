//
//  Scheduler.swift
//  standup_iPhone
//
//  Hands the planned reminders to iOS, and moves them when you've been up.
//

import Foundation
import UserNotifications

@MainActor
enum Scheduler {
    /// iOS keeps at most 64 pending notifications per app.
    static let maxPending = 64

    // Default notification alert: on silent mode it is just a vibration.
    // (iOS doesn't let apps set a custom vibration pattern on a notification.)
    static let sound = UNNotificationSound.default

    /// Goes up with every new plan, so an older one still being handed to iOS knows to stop.
    private static var generation = 0

    /// True when the reminders can repeat on their own. With stand sensing on they can't,
    /// because each one depends on when you were last up.
    static func usesRepeating(_ s: ReminderSettings, sensing: Bool) -> Bool {
        !sensing && s.times.count * (s.weekdaysOnly ? 5 : 1) <= maxPending
    }

    /// Schedules everything afresh. Returns false if notifications aren't allowed.
    static func schedule(_ s: ReminderSettings, sensing: Bool) async -> Bool {
        let allowed = try? await UNUserNotificationCenter.current().requestAuthorization(options: [.alert, .sound])
        guard allowed == true else {
            cancel()
            return false
        }
        var lastUp: Date?
        if sensing { lastUp = try? await StandTracker().lastUp(s) }
        guard !Task.isCancelled else { return true }
        await deliver(plan(s, sensing: sensing, lastUp: lastUp), s, sensing: sensing)
        return true
    }

    /// Moves the upcoming reminders if you've been up since they were planned.
    static func update() async {
        let d = UserDefaults.standard
        guard d.bool(forKey: "enabled"), d.bool(forKey: "sensing") else { return }

        // Health data can't be read while iPhone is locked. Keep the current reminders if so.
        let lastUp: Date?
        do { lastUp = try await StandTracker().lastUp(.saved) } catch { return }

        // Settings may have changed during the wait.
        guard d.bool(forKey: "enabled"), d.bool(forKey: "sensing") else { return }
        let s = ReminderSettings.saved
        let dates = plan(s, sensing: true, lastUp: lastUp)
        guard dates != ReminderLog.upcoming() else { return }
        await deliver(dates, s, sensing: true)
    }

    static func cancel() {
        generation += 1
        ReminderLog.replaceUpcoming(with: [])
        UNUserNotificationCenter.current().removeAllPendingNotificationRequests()
    }

    private static func plan(_ s: ReminderSettings, sensing: Bool, lastUp: Date?) -> [Date] {
        let now = Date()
        return ReminderPlan.upcoming(s, lastUp: lastUp,
                                     lastReminder: sensing ? ReminderLog.sentToday(now: now).last : nil,
                                     now: now, limit: maxPending)
    }

    private static func deliver(_ dates: [Date], _ s: ReminderSettings, sensing: Bool) async {
        cancel()
        let mine = generation
        ReminderLog.replaceUpcoming(with: dates)

        if usesRepeating(s, sensing: sensing) {
            let weekdays: [Int?] = s.weekdaysOnly ? [2, 3, 4, 5, 6] : [nil]   // 2 = Monday ... 6 = Friday
            for t in s.times {
                for wd in weekdays {
                    guard mine == generation else { return }
                    var comps = DateComponents()
                    comps.hour = t / 60
                    comps.minute = t % 60
                    comps.weekday = wd
                    await add(id: "standup-\(t)-\(wd ?? 0)", comps: comps, repeats: true, s)
                }
            }
        } else {
            // One at a time, 64 at most. Topped up whenever the app is opened or Health wakes it.
            for date in dates {
                guard mine == generation else { return }
                let comps = Calendar.current.dateComponents([.year, .month, .day, .hour, .minute], from: date)
                await add(id: "standup-\(Int(date.timeIntervalSince1970))", comps: comps, repeats: false, s)
            }
        }
    }

    private static func add(id: String, comps: DateComponents, repeats: Bool, _ s: ReminderSettings) async {
        let content = UNMutableNotificationContent()
        content.title = "Time to stand up"
        content.body = "Stand and move for \(s.activityMinutes) minute\(s.activityMinutes == 1 ? "" : "s")."
        content.sound = sound
        content.interruptionLevel = .timeSensitive

        let trigger = UNCalendarNotificationTrigger(dateMatching: comps, repeats: repeats)
        try? await UNUserNotificationCenter.current()
            .add(UNNotificationRequest(identifier: id, content: content, trigger: trigger))
    }
}
