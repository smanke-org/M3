import Charts
import SwiftUI

// Cards modeled on HabitLens's reports: stat tiles with sparklines, a year
// heatmap with streaks, a weekly rhythm grid, weekly stacked bars and the
// monthly app mix. They share ChartCard's look (gray rounded card, 12 pt title).

private func dynamicColor(light: Int, dark: Int) -> Color {
    Color(NSColor(name: nil) { appearance in
        let hex = appearance.bestMatch(from: [.darkAqua, .aqua]) == .darkAqua ? dark : light
        return NSColor(srgbRed: CGFloat((hex >> 16) & 0xFF) / 255, green: CGFloat((hex >> 8) & 0xFF) / 255,
                       blue: CGFloat(hex & 0xFF) / 255, alpha: 1)
    })
}

/// Empty cells in the heatmap and rhythm grids.
private let emptyCell = Color.gray.opacity(0.16)

/// Four shades of the pointer blue, light to dark, for magnitude grids.
private let levelOpacities: [Double] = [0.3, 0.5, 0.75, 1.0]

/// Splits the non-zero values into quartiles so a few huge days don't wash
/// out the rest. Returns 0 for nothing, 1–4 otherwise.
private struct Levels {
    private let cuts: [Double]

    init(_ values: [Double]) {
        let sorted = values.filter { $0 > 0 }.sorted()
        guard !sorted.isEmpty else { cuts = []; return }
        cuts = [0.25, 0.5, 0.75].map { sorted[min(sorted.count - 1, Int(Double(sorted.count) * $0))] }
    }

    func level(_ value: Double) -> Int {
        guard value > 0 else { return 0 }
        return 1 + cuts.filter { value > $0 }.count
    }

    static func color(_ level: Int) -> Color {
        level == 0 ? emptyCell : SeriesColor.pointer.opacity(levelOpacities[level - 1])
    }
}

private struct CardChrome<Content: View>: View {
    let title: String
    var trailing: AnyView? = nil
    @ViewBuilder var content: Content

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack(spacing: 10) {
                Text(title).font(.system(size: 12, weight: .semibold))
                Spacer()
                trailing
            }
            content
        }
        .padding(10)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(RoundedRectangle(cornerRadius: 12, style: .continuous).fill(Color.gray.opacity(0.08)))
    }
}

private func swatchLegend(_ items: [(String, Color)]) -> some View {
    HStack(spacing: 10) {
        ForEach(items, id: \.0) { item in
            HStack(spacing: 4) {
                RoundedRectangle(cornerRadius: 2).fill(item.1).frame(width: 8, height: 8)
                Text(item.0)
            }
        }
    }
    .font(.system(size: 10))
    .foregroundStyle(.secondary)
}

/// Short enough for a small tile: whole feet under a mile, tenths of a mile above.
private func distanceText(miles: Double) -> String {
    miles < 1
        ? "\((miles * 5280).rounded().formatted(.number.precision(.fractionLength(0)))) ft"
        : "\(miles.formatted(.number.precision(.fractionLength(1)))) mi"
}

// MARK: - Stat tiles (top of the menu)

struct StatTilesView: View {
    @ObservedObject var viewModel: HistoryViewModel

    var body: some View {
        Grid(horizontalSpacing: 8, verticalSpacing: 8) {
            GridRow {
                tile("Moved", viewModel.thisMacText, "All Macs: \(viewModel.allMacsText)",
                     viewModel.yearDays.suffix(14).map(\.points), SeriesColor.pointer)
                tile("Scrolled", viewModel.scrolledThisMacText, "All Macs: \(viewModel.scrolledAllMacsText)",
                     viewModel.scrollYearDays.suffix(14).map(\.points), SeriesColor.scroll)
            }
            GridRow {
                tile("Clicks today", (viewModel.clicks14.last ?? 0).formatted(), "This Mac · 14 days below",
                     viewModel.clicks14.map(Double.init), SeriesColor.pointer)
                tile("Keystrokes today", (viewModel.keystrokes14.last ?? 0).formatted(), "This Mac · 14 days below",
                     viewModel.keystrokes14.map(Double.init), SeriesColor.pointer)
            }
        }
    }

    private func tile(_ label: String, _ value: String, _ caption: String, _ series: [Double], _ color: Color) -> some View {
        VStack(alignment: .leading, spacing: 2) {
            Text(label).font(.system(size: 10)).foregroundStyle(.secondary)
            Text(value)
                .font(.system(size: 16, weight: .semibold, design: .rounded))
                .monospacedDigit()
                .lineLimit(1)
                .minimumScaleFactor(0.7)
            Text(caption).font(.system(size: 9)).foregroundStyle(.secondary).lineLimit(1).truncationMode(.middle)
            Sparkline(values: series, color: color).frame(height: 16).padding(.top, 2)
        }
        .padding(8)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(RoundedRectangle(cornerRadius: 10, style: .continuous).fill(Color.gray.opacity(0.08)))
        .help("\(label): last 14 days, today on the right")
    }
}

/// A step line (the values are per-day buckets, not a continuous measure).
private struct Sparkline: View {
    let values: [Double]
    let color: Color

    var body: some View {
        Canvas { context, size in
            guard values.count > 1 else { return }
            let top = max(values.max() ?? 0, 0.000_001)
            let step = size.width / CGFloat(values.count)
            func y(_ v: Double) -> CGFloat { size.height - 1 - CGFloat(v / top) * (size.height - 2) }
            var path = Path()
            for (i, v) in values.enumerated() {
                let x0 = CGFloat(i) * step, x1 = x0 + step
                if i == 0 { path.move(to: CGPoint(x: x0, y: y(v))) } else { path.addLine(to: CGPoint(x: x0, y: y(v))) }
                path.addLine(to: CGPoint(x: x1, y: y(v)))
            }
            context.stroke(path, with: .color(color), style: StrokeStyle(lineWidth: 1.5, lineCap: .round, lineJoin: .round))
        }
    }
}

// MARK: - A: Year heatmap with streaks

struct HeatmapCard: View {
    @ObservedObject var viewModel: HistoryViewModel
    private static let weeks = 53
    private static let gap: CGFloat = 1.5

    private var calendar: Calendar {
        var calendar = Calendar.current
        calendar.firstWeekday = 2
        return calendar
    }

    /// Columns of seven days (Monday first); nil for days after today.
    private var columns: [[Double?]] {
        let today = calendar.startOfDay(for: Date())
        let thisWeek = calendar.dateInterval(of: .weekOfYear, for: today)?.start ?? today
        let first = calendar.date(byAdding: .weekOfYear, value: -(Self.weeks - 1), to: thisWeek) ?? thisWeek
        let miles = Dictionary(viewModel.yearDays.map { ($0.start, $0.points) }, uniquingKeysWith: +)
        return (0..<Self.weeks).map { week in
            (0..<7).map { day in
                guard let date = calendar.date(byAdding: .day, value: week * 7 + day, to: first), date <= today else { return nil }
                return miles[date] ?? 0
            }
        }
    }

    private var currentStreak: Int {
        var days = viewModel.yearDays.map(\.points)
        if days.last == 0 { days.removeLast() } // today hasn't started yet: the streak is still alive
        return days.reversed().prefix { $0 > 0 }.count
    }

    private var bestStreak: Int {
        var best = 0, run = 0
        for value in viewModel.yearDays.map(\.points) {
            run = value > 0 ? run + 1 : 0
            best = max(best, run)
        }
        return best
    }

    var body: some View {
        CardChrome(title: MenuCard.heatmap.title) {
            HStack(spacing: 6) {
                stat("\(currentStreak)", currentStreak == 1 ? "day streak" : "day streak", "flame.fill", .orange)
                stat("\(bestStreak)", "best streak", "trophy.fill", .yellow)
                stat(distanceText(miles: viewModel.yearDays.last?.points ?? 0), "today", "cursorarrow.motionlines", SeriesColor.pointer)
            }
            let columns = self.columns
            let levels = Levels(columns.flatMap { $0.compactMap { $0 } })
            Canvas { context, size in
                let cell = (size.width - Self.gap * CGFloat(Self.weeks - 1)) / CGFloat(Self.weeks)
                for (w, column) in columns.enumerated() {
                    for (d, value) in column.enumerated() {
                        guard let value else { continue }
                        let rect = CGRect(x: CGFloat(w) * (cell + Self.gap), y: CGFloat(d) * (cell + Self.gap), width: cell, height: cell)
                        context.fill(Path(roundedRect: rect, cornerRadius: 1), with: .color(Levels.color(levels.level(value))))
                    }
                }
            }
            .aspectRatio(CGFloat(Self.weeks) / 7, contentMode: .fit)
            HStack(spacing: 3) {
                Text("Last 12 months").foregroundStyle(.secondary)
                Spacer()
                Text("Less").foregroundStyle(.secondary)
                ForEach(0..<5) { RoundedRectangle(cornerRadius: 1).fill(Levels.color($0)).frame(width: 7, height: 7) }
                Text("More").foregroundStyle(.secondary)
            }
            .font(.system(size: 9))
        }
    }

    private func stat(_ value: String, _ caption: String, _ symbol: String, _ tint: Color) -> some View {
        HStack(spacing: 5) {
            Image(systemName: symbol).font(.system(size: 11)).foregroundStyle(tint)
            VStack(alignment: .leading, spacing: 0) {
                Text(value).font(.system(size: 13, weight: .semibold, design: .rounded)).monospacedDigit().lineLimit(1)
                    .minimumScaleFactor(0.75)
                Text(caption).font(.system(size: 9)).foregroundStyle(.secondary).lineLimit(1)
            }
        }
        .padding(.horizontal, 7).padding(.vertical, 5)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(RoundedRectangle(cornerRadius: 8, style: .continuous).fill(Color.gray.opacity(0.1)))
    }
}

// MARK: - B: Weekly rhythm

struct RhythmCard: View {
    @ObservedObject var viewModel: HistoryViewModel
    private static let days = ["M", "T", "W", "T", "F", "S", "S"]
    private static let dayNames = ["Monday", "Tuesday", "Wednesday", "Thursday", "Friday", "Saturday", "Sunday"]
    private static let labelWidth: CGFloat = 12
    private static let gap: CGFloat = 2

    private var peak: String {
        var best = (day: 0, hour: 0, value: 0.0)
        for (d, row) in viewModel.rhythm.enumerated() {
            for (h, value) in row.enumerated() where value > best.value { best = (d, h, value) }
        }
        guard best.value > 0 else { return "Fills in as you use the mouse." }
        return "Busiest: \(Self.dayNames[best.day])s at \(Self.hourText(best.hour))"
    }

    private static func hourText(_ hour: Int) -> String {
        let h = hour % 12 == 0 ? 12 : hour % 12
        return "\(h) \(hour < 12 ? "AM" : "PM")"
    }

    var body: some View {
        CardChrome(title: MenuCard.rhythm.title,
                   trailing: AnyView(Text("This Mac · 8 weeks").font(.system(size: 10)).foregroundStyle(.secondary))) {
            let grid = viewModel.rhythm
            let levels = Levels(grid.flatMap { $0 })
            Canvas { context, size in
                let cell = (size.width - Self.labelWidth - Self.gap * 23) / 24
                let rowHeight = (size.height - Self.gap * 6) / 7
                for (d, row) in grid.enumerated() {
                    let y = CGFloat(d) * (rowHeight + Self.gap)
                    context.draw(Text(Self.days[d]).font(.system(size: 8)).foregroundColor(.secondary),
                                 at: CGPoint(x: 4, y: y + rowHeight / 2))
                    for (h, value) in row.enumerated() {
                        let rect = CGRect(x: Self.labelWidth + CGFloat(h) * (cell + Self.gap), y: y, width: cell, height: rowHeight)
                        context.fill(Path(roundedRect: rect, cornerRadius: 1.5), with: .color(Levels.color(levels.level(value))))
                    }
                }
            }
            .frame(height: 76)
            HStack(spacing: 0) {
                Color.clear.frame(width: Self.labelWidth)
                ForEach(["12a", "6a", "12p", "6p"], id: \.self) { label in
                    Text(label).frame(maxWidth: .infinity, alignment: .leading)
                }
            }
            .font(.system(size: 9))
            .foregroundStyle(.secondary)
            Text(peak).font(.system(size: 10)).foregroundStyle(.secondary)
        }
    }
}

// MARK: - D: By week, stacked

struct WeeklyBarsCard: View {
    @ObservedObject var viewModel: HistoryViewModel
    private static let weekCount = 12

    private struct Bar: Identifiable {
        let week: Date
        let series: String
        let miles: Double
        var id: String { "\(week.timeIntervalSince1970)-\(series)" }
    }

    private var bars: [Bar] {
        var calendar = Calendar.current
        calendar.firstWeekday = 2
        let thisWeek = calendar.dateInterval(of: .weekOfYear, for: Date())?.start ?? Date()
        let first = calendar.date(byAdding: .weekOfYear, value: -(Self.weekCount - 1), to: thisWeek) ?? thisWeek
        func weekly(_ days: [MileageHistoryStore.Bucket]) -> [Date: Double] {
            var sums: [Date: Double] = [:]
            for day in days where day.start >= first {
                let week = calendar.dateInterval(of: .weekOfYear, for: day.start)?.start ?? day.start
                sums[week, default: 0] += day.points
            }
            return sums
        }
        let pointer = weekly(viewModel.yearDays), scroll = weekly(viewModel.scrollYearDays)
        return (0..<Self.weekCount).compactMap { calendar.date(byAdding: .weekOfYear, value: $0, to: first) }.flatMap { week in
            [Bar(week: week, series: "Pointer", miles: pointer[week] ?? 0),
             Bar(week: week, series: "Scroll", miles: scroll[week] ?? 0)]
        }
    }

    var body: some View {
        let bars = self.bars
        let useFeet = Dictionary(grouping: bars, by: \.week).values.map { $0.reduce(0) { $0 + $1.miles } }.max() ?? 0 < 1
        CardChrome(title: MenuCard.byWeek.title,
                   trailing: AnyView(swatchLegend([("Pointer", SeriesColor.pointer), ("Scroll", SeriesColor.scroll)]))) {
            Chart(bars) { bar in
                BarMark(x: .value("Week", bar.week, unit: .weekOfYear),
                        y: .value(useFeet ? "Feet" : "Miles", useFeet ? bar.miles * 5280 : bar.miles))
                    .foregroundStyle(by: .value("Series", bar.series))
                    .cornerRadius(2)
            }
            .chartForegroundStyleScale(["Pointer": SeriesColor.pointer, "Scroll": SeriesColor.scroll])
            .chartLegend(.hidden)
            .chartYAxis {
                AxisMarks(position: .trailing, values: .automatic(desiredCount: 3)) { value in
                    AxisGridLine().foregroundStyle(Color.gray.opacity(0.2))
                    AxisValueLabel {
                        if let v = value.as(Double.self) {
                            Text("\(v.formatted(.number.precision(.fractionLength(0...1)))) \(useFeet ? "ft" : "mi")")
                                .font(.system(size: 9)).foregroundStyle(.secondary)
                        }
                    }
                }
            }
            .chartXAxis {
                AxisMarks(values: .stride(by: .weekOfYear, count: 3)) { value in
                    AxisValueLabel {
                        if let d = value.as(Date.self) {
                            Text(d, format: .dateTime.month(.abbreviated).day()).font(.system(size: 9)).foregroundStyle(.secondary)
                        }
                    }
                }
            }
            .frame(height: 110)
        }
    }
}

// MARK: - F: App mix by month

struct AppMixCard: View {
    @ObservedObject var viewModel: HistoryViewModel

    /// Categorical slots in fixed order (blue, orange, aqua, yellow), Other gray.
    private static let palette: [Color] = [
        dynamicColor(light: 0x257DE0, dark: 0x338CED), dynamicColor(light: 0xF47230, dark: 0xE76624),
        dynamicColor(light: 0x00B894, dark: 0x00A888), dynamicColor(light: 0xF2A600, dark: 0xD28E05),
    ]

    private func color(for app: AppMix.App, at index: Int) -> Color {
        app.id == "other" ? Color.gray.opacity(0.55) : Self.palette[index % Self.palette.count]
    }

    private struct Segment: Identifiable {
        let month: Date
        let app: String
        let share: Double
        var id: String { "\(month.timeIntervalSince1970)-\(app)" }
    }

    private var segments: [Segment] {
        let mix = viewModel.appMix
        return mix.months.flatMap { month -> [Segment] in
            let apps = mix.points[month] ?? [:]
            let total = apps.values.reduce(0, +)
            guard total > 0 else { return [] }
            return mix.apps.map { Segment(month: month, app: $0.name, share: (apps[$0.id] ?? 0) / total) }
        }
    }

    var body: some View {
        let mix = viewModel.appMix
        CardChrome(title: MenuCard.appMix.title,
                   trailing: AnyView(Text("Share of pointer miles").font(.system(size: 10)).foregroundStyle(.secondary))) {
            if segments.isEmpty {
                Text("Fills in month by month as you use your apps.")
                    .font(.system(size: 11)).foregroundStyle(.secondary)
                    .frame(maxWidth: .infinity, minHeight: 110)
            } else {
                Chart(segments) { segment in
                    BarMark(x: .value("Month", segment.month, unit: .month), y: .value("Share", segment.share))
                        .foregroundStyle(by: .value("App", segment.app))
                }
                .chartForegroundStyleScale(domain: mix.apps.map(\.name),
                                           range: mix.apps.enumerated().map { color(for: $1, at: $0) })
                .chartLegend(.hidden)
                .chartYAxis {
                    AxisMarks(position: .trailing, values: [0, 0.5, 1]) { value in
                        AxisGridLine().foregroundStyle(Color.gray.opacity(0.2))
                        AxisValueLabel {
                            if let v = value.as(Double.self) {
                                Text(v, format: .percent).font(.system(size: 9)).foregroundStyle(.secondary)
                            }
                        }
                    }
                }
                .chartXAxis {
                    AxisMarks(values: mix.months) { value in
                        AxisValueLabel {
                            if let d = value.as(Date.self) {
                                Text(d, format: .dateTime.month(.abbreviated)).font(.system(size: 9)).foregroundStyle(.secondary)
                            }
                        }
                    }
                }
                .frame(height: 110)
            }
            LazyVGrid(columns: [GridItem(.adaptive(minimum: 88), alignment: .leading)], alignment: .leading, spacing: 3) {
                ForEach(Array(mix.apps.enumerated()), id: \.element.id) { index, app in
                    HStack(spacing: 4) {
                        RoundedRectangle(cornerRadius: 2).fill(color(for: app, at: index)).frame(width: 8, height: 8)
                        Text(app.name).lineLimit(1)
                    }
                }
            }
            .font(.system(size: 10))
            .foregroundStyle(.secondary)
        }
    }
}
