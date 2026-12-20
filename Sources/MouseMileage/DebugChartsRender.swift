#if DEBUG
import AppKit
import SwiftUI

/// `M3_DEBUG_CHARTS=<folder>`: draws the menu (stat tiles + cards) and the
/// two-column flyout with sample data, light and dark, to PNGs, then quits.
@MainActor
enum DebugChartsRender {
    static func run(folder: String) {
        let model = HistoryViewModel()
        fill(model)
        let battery = BatteryViewModel()
        for (name, appearance) in [("light", NSAppearance.Name.aqua), ("dark", .darkAqua)] {
            render(MenuChartsView(viewModel: model, batteryViewModel: battery, cards: [.todayByHour, .heatmap]),
                   appearance, to: "\(folder)/menu-\(name).png")
            render(MenuChartsView(viewModel: model, batteryViewModel: battery,
                                  cards: [.heatmap, .rhythm, .byWeek, .appMix],
                                  showsTotals: false, columns: 2),
                   appearance, to: "\(folder)/flyout-\(name).png")
        }
        exit(0)
    }

    private static func fill(_ model: HistoryViewModel) {
        var rng = SystemRandomNumberGenerator()
        let calendar = Calendar.current
        let today = calendar.startOfDay(for: Date())
        func day(_ back: Int) -> Date { calendar.date(byAdding: .day, value: -back, to: today) ?? today }
        model.yearDays = (0...370).reversed().map { back in
            let weekday = calendar.component(.weekday, from: day(back))
            let off = Double.random(in: 0...1, using: &rng) < 0.08
            let base = weekday == 1 || weekday == 7 ? 0.4 : 2.2
            return .init(start: day(back), points: off ? 0 : base * Double.random(in: 0.3...1.6, using: &rng))
        }
        // A long tile value, to check it fits.
        model.yearDays[model.yearDays.count - 1].points = 2.37
        model.scrollYearDays = model.yearDays.map { .init(start: $0.start, points: $0.points * 0.35) }
        model.clicks14 = (0..<14).map { _ in Int.random(in: 1200...4200, using: &rng) }
        model.keystrokes14 = (0..<14).map { _ in Int.random(in: 8000...26000, using: &rng) }
        model.rhythm = (0..<7).map { d in (0..<24).map { h in
            let work = d < 5 && (8...18).contains(h)
            return work ? Double.random(in: 0.1...0.4, using: &rng) : (7...22).contains(h) ? Double.random(in: 0...0.08, using: &rng) : 0
        } }
        let thisMonth = calendar.date(from: calendar.dateComponents([.year, .month], from: Date())) ?? Date()
        let months = (0..<6).reversed().compactMap { calendar.date(byAdding: .month, value: -$0, to: thisMonth) }
        let apps = [("safari", "Safari"), ("xcode", "Xcode"), ("word", "Microsoft Word"), ("finder", "Finder"), ("other", "Other")]
        var points: [Date: [String: Double]] = [:]
        for month in months { for app in apps { points[month, default: [:]][app.0] = Double.random(in: 1...10, using: &rng) } }
        model.appMix = AppMix(months: months, apps: apps.map { AppMix.App(id: $0.0, name: $0.1) }, points: points)
        model.thisMacText = "1,412.6 mi"
        model.allMacsText = "2,031.2 mi · 3 Macs"
        model.scrolledThisMacText = "84.3 mi"
        model.scrolledAllMacsText = "120.9 mi · 3 Macs"
    }

    private static func render<V: View>(_ view: V, _ appearance: NSAppearance.Name, to path: String) {
        let hosting = NSHostingView(rootView: view.background(Color(nsColor: .windowBackgroundColor)))
        hosting.appearance = NSAppearance(named: appearance)
        hosting.frame.size = hosting.fittingSize
        let window = NSWindow(contentRect: hosting.frame, styleMask: [.borderless], backing: .buffered, defer: false)
        window.contentView = hosting
        hosting.layoutSubtreeIfNeeded()
        RunLoop.main.run(until: Date().addingTimeInterval(0.4))
        // 2x, so the pictures are sharp on a website too.
        guard let rep = NSBitmapImageRep(bitmapDataPlanes: nil, pixelsWide: Int(hosting.bounds.width * 2),
                                         pixelsHigh: Int(hosting.bounds.height * 2), bitsPerSample: 8, samplesPerPixel: 4,
                                         hasAlpha: true, isPlanar: false, colorSpaceName: .deviceRGB, bytesPerRow: 0,
                                         bitsPerPixel: 0) else { return }
        rep.size = hosting.bounds.size
        hosting.cacheDisplay(in: hosting.bounds, to: rep)
        try? rep.representation(using: .png, properties: [:])?.write(to: URL(fileURLWithPath: path))
    }
}
#endif
