import Combine
import Foundation

/// Feeds the totals and mileage charts shown in the menu bar dropdown.
///
/// The charts combine every Mac on the iCloud account; the "This Mac" line stays
/// this Mac's own. (The menu bar title is set by `MenuBarSettings`.)
final class HistoryViewModel: ObservableObject {
    @Published var byHour: [MileageHistoryStore.Bucket] = []
    @Published var byDay: [MileageHistoryStore.Bucket] = []
    @Published var yearToDate: [MileageHistoryStore.Bucket] = []
    /// Distance scrolled, drawn as a second line on the same charts.
    @Published var scrollByHour: [MileageHistoryStore.Bucket] = []
    @Published var scrollByDay: [MileageHistoryStore.Bucket] = []
    @Published var scrollYearToDate: [MileageHistoryStore.Bucket] = []
    @Published var scrolledThisMacText = ""
    @Published var scrolledAllMacsText = ""

    @Published var thisMacText = ""

    /// Daily miles across Macs for the last 371 days (oldest first), for the
    /// heatmap, weekly bars and sparklines; scroll alongside.
    @Published var yearDays: [MileageHistoryStore.Bucket] = []
    @Published var scrollYearDays: [MileageHistoryStore.Bucket] = []
    /// Clicks and keystrokes per day on this Mac, last 14 days, oldest first.
    @Published var clicks14: [Int] = []
    @Published var keystrokes14: [Int] = []
    /// Miles moved per weekday (0 = Monday) and hour on this Mac, last 8 weeks.
    @Published var rhythm: [[Double]] = Array(repeating: Array(repeating: 0, count: 24), count: 7)
    /// The App Mix card's data.
    @Published var appMix = AppMix.empty
    @Published var allMacsText = ""
    /// Caption naming whose data the Top Apps card and charts show.
    @Published var chartsScopeText = ""

    /// The top five apps for the chosen range, and everything else rolled up.
    @Published var topApps: [AppRanking.Row] = []
    @Published var otherAppsCount = 0
    @Published var otherAppsUsage = AppUsage()
    /// Remembered across launches.
    @Published var appRange: AppUsageRange = HistoryViewModel.savedAppRange {
        didSet {
            AppDefaults.store.set(appRange.rawValue, forKey: Self.appRangeKey)
            refreshApps()
        }
    }

    static let topAppCount = 5
    private static let appRangeKey = "topApps.range"
    private static var savedAppRange: AppUsageRange {
        AppDefaults.store.string(forKey: appRangeKey).flatMap(AppUsageRange.init(rawValue:)) ?? .today
    }

    private var syncObserver: NSObjectProtocol?

    init() {
        refresh()
        // A read of the other Macs' files finishes after the menu has opened;
        // refresh then, so the open menu updates rather than showing stale numbers.
        syncObserver = NotificationCenter.default.addObserver(
            forName: CloudSync.didUpdateNotification, object: nil, queue: .main
        ) { [weak self] _ in
            self?.refresh()
        }
    }

    deinit {
        if let syncObserver { NotificationCenter.default.removeObserver(syncObserver) }
    }

    func refresh() {
        let history = MileageHistoryStore.shared
        let sync = CloudSync.shared
        let remote = sync.activeRemoteRecords

        let hourly = history.merge([history.hourlyBuckets] + remote.map(\.hourly), unit: .hour)
        let daily = history.merge([history.dailyBuckets] + remote.map(\.daily), unit: .day)
        byHour = history.todayByHour(from: hourly)
        byDay = history.last7Days(from: daily)
        yearToDate = history.yearToDate(from: daily)

        let scroll = MileageHistoryStore.scroll
        let scrollHourly = scroll.merge([scroll.hourlyBuckets] + remote.map { $0.scrollHourly ?? [] }, unit: .hour)
        let scrollDaily = scroll.merge([scroll.dailyBuckets] + remote.map { $0.scrollDaily ?? [] }, unit: .day)
        scrollByHour = scroll.todayByHour(from: scrollHourly)
        scrollByDay = scroll.last7Days(from: scrollDaily)
        scrollYearToDate = scroll.yearToDate(from: scrollDaily)

        let calendar = Calendar.current
        let yearStart = calendar.date(byAdding: .day, value: -370, to: calendar.startOfDay(for: Date())) ?? Date()
        yearDays = history.days(from: yearStart, source: daily)
        scrollYearDays = scroll.days(from: yearStart, source: scrollDaily)
        let counts = HabitCounts.shared
        clicks14 = Self.last14(counts.clicksPerDay())
        keystrokes14 = Self.last14(counts.keystrokesPerDay())
        rhythm = Self.rhythm(from: history.hourlyBuckets)

        scrolledThisMacText = MetricsStore.distanceText(forPoints: MetricsStore.shared.scrollPoints, fine: true)
        // Always a row, like Moved All Macs: the menu's height is measured
        // once, so a row that appeared later would be clipped.
        // The same Mac count as Moved All Macs, from the same source, so the
        // two rows can't disagree.
        scrolledAllMacsText = sync.isAvailable
            ? "\(MetricsStore.distanceText(forPoints: sync.allMacsScrollPoints, fine: true)) · \(Self.macCountText(sync.macCount))"
            : "iCloud Drive is off"

        thisMacText = MetricsStore.distanceText(forPoints: MetricsStore.shared.totalPoints, fine: true)

        if !sync.isAvailable {
            allMacsText = "iCloud Drive is off"
            chartsScopeText = "Apps and charts: this Mac only (iCloud Drive is off)"
        } else {
            let macs = Self.macCountText(sync.macCount)
            allMacsText = "\(MetricsStore.distanceText(forPoints: sync.allMacsPoints, fine: true)) · \(macs)"
            chartsScopeText = sync.macCount == 1 ? "Apps and charts: this Mac (no other Macs synced yet)" : "Apps and charts: all \(macs) combined"
        }

        refreshApps()
    }

    static func macCountText(_ count: Int) -> String {
        count == 1 ? "1 Mac" : "\(count) Macs"
    }

    private static let dayKey: DateFormatter = {
        let f = DateFormatter()
        f.locale = Locale(identifier: "en_US_POSIX")
        f.timeZone = .current
        f.dateFormat = "yyyy-MM-dd"
        return f
    }()

    private static func last14(_ perDay: [String: Int]) -> [Int] {
        let calendar = Calendar.current
        let today = calendar.startOfDay(for: Date())
        return (0..<14).reversed().map { back in
            let day = calendar.date(byAdding: .day, value: -back, to: today) ?? today
            return perDay[dayKey.string(from: day)] ?? 0
        }
    }

    static func rhythm(from hourly: [MileageHistoryStore.Bucket]) -> [[Double]] {
        var grid = Array(repeating: Array(repeating: 0.0, count: 24), count: 7)
        let calendar = Calendar.current
        let cutoff = calendar.date(byAdding: .day, value: -56, to: calendar.startOfDay(for: Date())) ?? .distantPast
        for bucket in hourly where bucket.start >= cutoff {
            let parts = calendar.dateComponents([.weekday, .hour], from: bucket.start)
            guard let weekday = parts.weekday, let hour = parts.hour else { continue }
            grid[(weekday + 5) % 7][hour] += MileageHistoryStore.miles(fromPoints: bucket.points)
        }
        return grid
    }

    func refreshApps() {
        let store = AppUsageStore.shared
        let ranking = AppUsageStore.ranking(range: appRange, snapshots: CloudSync.shared.appSnapshots,
                                            calendar: store.localCalendar)
        topApps = Array(ranking.rows.prefix(Self.topAppCount))
        let rest = ranking.rows.dropFirst(Self.topAppCount)
        otherAppsCount = rest.count
        otherAppsUsage = rest.reduce(into: AppUsage()) { $0.add($1.usage) }
        let mix = AppUsageStore.monthlyMix(snapshots: CloudSync.shared.appSnapshots, calendar: store.localCalendar)
        appMix = AppMix(months: mix.months, apps: mix.apps.map { AppMix.App(id: $0.id, name: $0.name) }, points: mix.points)
    }
}

/// Share of pointer distance per app per month, for the App Mix card.
struct AppMix: Equatable {
    struct App: Equatable, Identifiable { let id: String; let name: String }
    var months: [Date]
    var apps: [App]
    var points: [Date: [String: Double]]
    static let empty = AppMix(months: [], apps: [], points: [:])
}
