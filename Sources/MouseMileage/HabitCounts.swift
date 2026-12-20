import Foundation

/// M3 Tracker's counts per day for HabitLens: feet the pointer moved (from the mileage
/// history, so a year of it shows at once), and clicks and keystrokes (counted per day from
/// now on). Only numbers are kept, for the last 400 days.
final class HabitCounts {
    static let shared = HabitCounts()

    private let defaults = AppDefaults.store
    private let clicksKey = "habitLens.clicksPerDay"
    private let keysKey = "habitLens.keystrokesPerDay"
    private var clicks: [String: Int]
    private var keystrokes: [String: Int]
    private var dirty = false
    private var changeQueued = false
    private var saveTimer: Timer?

    private let formatter: DateFormatter = {
        let f = DateFormatter()
        f.locale = Locale(identifier: "en_US_POSIX")
        f.timeZone = .current
        f.dateFormat = "yyyy-MM-dd"
        return f
    }()

    private init() {
        clicks = defaults.dictionary(forKey: clicksKey) as? [String: Int] ?? [:]
        keystrokes = defaults.dictionary(forKey: keysKey) as? [String: Int] ?? [:]
        saveTimer = Timer.scheduledTimer(withTimeInterval: 30, repeats: true) { [weak self] _ in self?.save() }
    }

    func recordClick() { clicks[today(), default: 0] += 1; changed() }
    func recordKeystroke() { keystrokes[today(), default: 0] += 1; changed() }

    func clicksPerDay() -> [String: Int] { clicks }
    func keystrokesPerDay() -> [String: Int] { keystrokes }

    /// Feet moved per day, from the pointer mileage history (72 points to the inch).
    func feetPerDay() -> [String: Int] {
        var days: [String: Int] = [:]
        for bucket in MileageHistoryStore.shared.dailyBuckets {
            days[formatter.string(from: bucket.start), default: 0] += Int((bucket.points / 72 / 12).rounded())
        }
        return days
    }

    func save() {
        guard dirty else { return }
        dirty = false
        clicks = HabitRecord.trimmed(clicks)
        keystrokes = HabitRecord.trimmed(keystrokes)
        defaults.set(clicks, forKey: clicksKey)
        defaults.set(keystrokes, forKey: keysKey)
    }

    private func today() -> String { formatter.string(from: Date()) }

    /// Tells the publisher once per minute at most; every event would be too many tasks.
    private func changed() {
        dirty = true
        guard !changeQueued else { return }
        changeQueued = true
        DispatchQueue.main.asyncAfter(deadline: .now() + 5) { [weak self] in
            self?.changeQueued = false
            MainActor.assumeIsolated { HabitPublisher.shared.countsDidChange() }
        }
    }
}
