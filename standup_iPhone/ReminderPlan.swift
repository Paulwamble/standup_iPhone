//
//  ReminderPlan.swift
//  standup_iPhone
//
//  Works out when the next stand-up reminders are due. With stand sensing on, the countdown
//  restarts from the last time you were up, or the last reminder that found you sitting.
//

import Foundation

struct ReminderSettings {
    var startMinutes: Int      // minutes after midnight
    var endMinutes: Int
    var interval: Int          // minutes between reminders
    var activityMinutes: Int   // how long to move
    var weekdaysOnly: Bool

    /// Reminder times (minutes after midnight) for a day with no movement:
    /// first one a full period after start, last one at or before end.
    var times: [Int] {
        guard interval > 0, endMinutes > startMinutes else { return [] }
        return Array(stride(from: startMinutes + interval, through: endMinutes, by: interval))
    }

    func runs(on day: Date, _ cal: Calendar = .current) -> Bool {
        !weekdaysOnly || (2...6).contains(cal.component(.weekday, from: day))   // 2 = Monday ... 6 = Friday
    }
}

enum ReminderPlan {
    /// The next `limit` reminders after `now`.
    ///
    /// Today's countdown runs from the latest of: the start time, the last time you were up,
    /// and the last reminder already sent. Later days start from the plain schedule.
    /// Pass nil for both dates to get the plain schedule today as well.
    static func upcoming(_ s: ReminderSettings, lastUp: Date?, lastReminder: Date?,
                         now: Date, limit: Int, calendar cal: Calendar = .current) -> [Date] {
        guard !s.times.isEmpty else { return [] }

        var dates: [Date] = []
        let today = cal.startOfDay(for: now)
        var day = today
        while dates.count < limit {
            if s.runs(on: day, cal),
               let start = date(s.startMinutes, on: day, cal),
               let end = date(s.endMinutes, on: day, cal) {
                var base = start
                if day == today {
                    for event in [lastUp, lastReminder] {
                        if let event, cal.isDate(event, inSameDayAs: now) { base = max(base, event) }
                    }
                }
                var next = base.addingTimeInterval(Double(s.interval) * 60)
                while next <= end && dates.count < limit {
                    if next > now { dates.append(next) }
                    next = next.addingTimeInterval(Double(s.interval) * 60)
                }
            }
            guard let tomorrow = cal.date(byAdding: .day, value: 1, to: day) else { break }
            day = tomorrow
        }
        return dates
    }

    /// The end of the last minute you were up: any stand time, or enough steps within five minutes.
    /// Both dictionaries map the start of a minute to that minute's total.
    static func lastUp(steps: [Date: Double], stand: [Date: Double], stepsNeeded: Int) -> Date? {
        let stood = stand.filter { $0.value > 0 }.keys.max()
        let walked = steps.filter { $0.value > 0 }.keys.sorted(by: >).first { minute in
            let recent = (0..<5).reduce(0.0) { $0 + (steps[minute.addingTimeInterval(Double(-60 * $1))] ?? 0) }
            return recent + 0.001 >= Double(stepsNeeded)
        }
        return [stood, walked].compactMap { $0 }.max()?.addingTimeInterval(60)
    }

    static func date(_ minutes: Int, on day: Date, _ cal: Calendar = .current) -> Date? {
        cal.date(bySettingHour: minutes / 60, minute: minutes % 60, second: 0, of: day)
    }
}

/// Remembers the reminders handed to iOS. Once a time has passed, that reminder was sent,
/// which is how the app knows today's reminders now that they don't come at fixed times.
enum ReminderLog {
    private static let key = "plannedReminders"

    private static var all: [Date] {
        (UserDefaults.standard.array(forKey: key) as? [Double] ?? []).map(Date.init(timeIntervalSince1970:))
    }

    static func sentToday(now: Date = Date()) -> [Date] {
        all.filter { $0 <= now && Calendar.current.isDate($0, inSameDayAs: now) }
    }

    static func upcoming(now: Date = Date()) -> [Date] {
        all.filter { $0 > now }
    }

    /// Replaces the reminders still to come, keeping the ones already sent today.
    static func replaceUpcoming(with dates: [Date], now: Date = Date()) {
        UserDefaults.standard.set((sentToday(now: now) + dates).map(\.timeIntervalSince1970), forKey: key)
    }
}
