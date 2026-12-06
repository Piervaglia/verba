import Charts
import SwiftUI

/// The numbers worked out from the daily totals, apart from the view so the view only lays out.
@MainActor
struct StatsSummary {
    /// The typing speed time saved is measured against: a fair touch typist, stated in the
    /// pane so the number is never read as more precise than it is.
    static let typingPace: Double = 40

    /// One bar of the chart: a day, or a whole month.
    struct Bar {
        let start: Date
        let words: Int
        let seconds: Double
        let dictations: Int
    }

    let totalWords: Int
    let dictations: Int
    let firstDay: Date?
    let todayWords: Int
    let streak: Int
    let activeDays: Int
    /// Words per minute of recording, silences included. Nil until there is a minute of audio.
    let pace: Double?
    let savedSeconds: Double?
    /// Time spent talking to Detta plus waiting for the text, at the measured pace.
    let dictatingSeconds: Double?
    /// What the same words would have taken at `typingPace`.
    let typingSeconds: Double
    let averageWait: Double?
    let topApps: [(bundleID: String, words: Int)]
    let longest: (seconds: Double, words: Int)?
    private let days: [String: DictationStats.Day]
    private let today: Date

    init(days: [String: DictationStats.Day], now: Date = Date()) {
        let calendar = Calendar.current
        self.days = days
        today = calendar.startOfDay(for: now)
        let all = days.values
        totalWords = all.reduce(0) { $0 + $1.words }
        dictations = all.reduce(0) { $0 + $1.dictations }
        firstDay = days.filter { $0.value.dictations > 0 }.keys.min().flatMap(Self.date)
        todayWords = days[DictationStats.dayKey(now)]?.words ?? 0
        activeDays = days.values.filter { $0.dictations > 0 }.count

        var run = 0
        var cursor = calendar.startOfDay(for: now)
        if (days[DictationStats.dayKey(cursor)]?.dictations ?? 0) == 0 {
            cursor = calendar.date(byAdding: .day, value: -1, to: cursor) ?? cursor
        }
        while (days[DictationStats.dayKey(cursor)]?.dictations ?? 0) > 0 {
            run += 1
            cursor = calendar.date(byAdding: .day, value: -1, to: cursor) ?? cursor
        }
        streak = run

        let timedWords = all.reduce(0) { $0 + $1.timedWords }
        let audio = all.reduce(0) { $0 + $1.audioSeconds }
        let wait = all.reduce(0) { $0 + $1.waitSeconds }
        let pace = audio >= 60 ? Double(timedWords) / audio * 60 : nil
        self.pace = pace
        averageWait = dictations > 0 ? wait / Double(dictations) : nil
        // Typing it, against saying it (at the measured pace) and waiting for the text.
        let typing = Double(totalWords) / Self.typingPace * 60
        typingSeconds = typing
        if let pace, pace > 0 {
            let speaking = Double(totalWords) / pace * 60
            dictatingSeconds = speaking + wait
            savedSeconds = max(0, typing - speaking - wait)
        } else {
            dictatingSeconds = nil
            savedSeconds = nil
        }

        var byApp: [String: Int] = [:]
        for day in all { byApp.merge(day.wordsByApp, uniquingKeysWith: +) }
        topApps = byApp.filter { $0.key != "unknown" && $0.value > 0 }
            .sorted { $0.value > $1.value }
            .prefix(5)
            .map { ($0.key, $0.value) }

        longest = all.max { $0.longestSeconds < $1.longestSeconds }
            .flatMap { $0.longestSeconds > 0 ? ($0.longestSeconds, $0.longestWords) : nil }
    }

    /// How many times faster than typing, counting the wait for the text as dictating time.
    var speedup: Double? {
        guard let dictatingSeconds, dictatingSeconds > 0 else { return nil }
        return typingSeconds / dictatingSeconds
    }

    /// One bar per day, today last. `count` nil means from the first day ever dictated.
    func dailyBars(last count: Int?) -> [Bar] {
        let calendar = Calendar.current
        let sinceFirst = firstDay.map { calendar.dateComponents([.day], from: $0, to: today).day ?? 0 } ?? 0
        let span = count ?? max(7, sinceFirst + 1)
        return (0..<span).reversed().compactMap { offset in
            guard let day = calendar.date(byAdding: .day, value: -offset, to: today) else { return nil }
            let record = days[DictationStats.dayKey(day)]
            return Bar(start: day, words: record?.words ?? 0, seconds: record?.audioSeconds ?? 0,
                       dictations: record?.dictations ?? 0)
        }
    }

    /// One bar per calendar month, from the first month dictated (at least six shown).
    func monthlyBars() -> [Bar] {
        let calendar = Calendar.current
        guard let thisMonth = calendar.dateInterval(of: .month, for: today)?.start else { return [] }
        let firstMonth = firstDay.flatMap { calendar.dateInterval(of: .month, for: $0)?.start } ?? thisMonth
        let months = max(6, (calendar.dateComponents([.month], from: firstMonth, to: thisMonth).month ?? 0) + 1)
        var totals: [Date: (Int, Double, Int)] = [:]
        for (key, day) in days {
            guard let date = Self.date(key), let month = calendar.dateInterval(of: .month, for: date)?.start else { continue }
            let old = totals[month] ?? (0, 0, 0)
            totals[month] = (old.0 + day.words, old.1 + day.audioSeconds, old.2 + day.dictations)
        }
        return (0..<months).reversed().compactMap { offset in
            guard let month = calendar.date(byAdding: .month, value: -offset, to: thisMonth) else { return nil }
            let total = totals[month] ?? (0, 0, 0)
            return Bar(start: month, words: total.0, seconds: total.1, dictations: total.2)
        }
    }

    private static func date(_ key: String) -> Date? {
        let parts = key.split(separator: "-").compactMap { Int($0) }
        guard parts.count == 3 else { return nil }
        return Calendar.current.date(from: DateComponents(year: parts[0], month: parts[1], day: parts[2]))
    }
}

/// How much has been dictated, how fast, and where.
///
/// One number leads: the lifetime word count, as large as the pane allows, because it is the
/// answer to "how much do I use this". Then the question that comes right after: what did it
/// cost and what did it give back. Time spent dictating against the time typing would have
/// taken, side by side as two bars, so the ratio is seen before it is read. Then every day,
/// then where the words went. The streak is a line among the facts: nice to know, not a goal.
struct StatsSettings: View {
    private let summary = StatsSummary(days: DictationStats.days)
    /// The pane's words are English, so its numbers and dates are too: "since 8 ottobre" in an
    /// English sentence reads as a bug.
    static let locale = Locale(identifier: "en_GB")

    var body: some View {
        if summary.dictations == 0 {
            ContentUnavailableView(
                "Nothing dictated yet",
                systemImage: "chart.bar",
                description: Text("Hold ⌃Space and talk. Your numbers start here.")
            )
        } else {
            ScrollView {
                VStack(alignment: .leading, spacing: 28) {
                    hero
                    tiles
                    if summary.dictatingSeconds != nil { comparison }
                    ActivityChart(summary: summary)
                    if !summary.topApps.isEmpty { apps }
                    facts
                }
                .padding(28)
                .frame(maxWidth: .infinity, alignment: .leading)
            }
        }
    }

    // MARK: Hero

    private var hero: some View {
        VStack(alignment: .leading, spacing: 4) {
            Text(summary.totalWords.formatted(.number.locale(Self.locale)))
                .font(.system(size: 56, weight: .bold, design: .rounded))
                .tracking(-1.5)
                .monospacedDigit()
                .contentTransition(.numericText())
            Text("words dictated")
                .font(.title3.weight(.medium))
            Text(heroCaption)
                .font(.callout)
                .foregroundStyle(.secondary)
        }
    }

    private var heroCaption: String {
        let count = "\(summary.dictations.formatted(.number.locale(Self.locale))) dictation\(summary.dictations == 1 ? "" : "s")"
        let today = summary.todayWords > 0 ? ", \(summary.todayWords.formatted(.number.locale(Self.locale))) words today" : ""
        guard let first = summary.firstDay else { return count + today }
        return "\(count) since \(first.formatted(.dateTime.day().month(.wide).locale(Self.locale)))\(today)"
    }

    // MARK: Tiles

    private var tiles: some View {
        HStack(spacing: 12) {
            StatTile(
                symbol: "waveform",
                title: "Time dictating",
                value: summary.dictatingSeconds.map(Self.duration) ?? "–",
                unit: nil,
                caption: summary.dictatingSeconds.map { "about \(Self.duration($0 / Double(max(1, summary.dictations)))) per dictation" }
                    ?? "after a minute of speech"
            )
            StatTile(
                symbol: "hourglass",
                title: "Time saved",
                value: summary.savedSeconds.map(Self.duration) ?? "–",
                unit: nil,
                caption: "against typing at \(Int(StatsSummary.typingPace)) words a minute"
            )
            StatTile(
                symbol: "hare",
                title: "Faster than typing",
                value: summary.speedup.map { String(format: "%.1f", $0) } ?? "–",
                unit: summary.speedup == nil ? nil : "×",
                caption: summary.pace.map { "\(Int($0.rounded())) wpm spoken against \(Int(StatsSummary.typingPace)) typed" }
                    ?? "after a minute of speech"
            )
        }
    }

    // MARK: Dictating against typing

    /// The same words two ways, as two bars on one scale: the short one is what it took,
    /// the long one what typing would have taken. The gap between them is the time saved.
    private var comparison: some View {
        VStack(alignment: .leading, spacing: 10) {
            SectionTitle("The same words, two ways")
            let dictating = summary.dictatingSeconds ?? 0
            let typing = max(summary.typingSeconds, dictating, 1)
            VStack(spacing: 8) {
                ComparisonRow(label: "Dictated", value: Self.duration(dictating),
                              fraction: dictating / typing, style: AnyShapeStyle(Color.accentColor))
                ComparisonRow(label: "Typed", value: Self.duration(summary.typingSeconds),
                              fraction: summary.typingSeconds / typing, style: AnyShapeStyle(.tertiary))
            }
            if let saved = summary.savedSeconds, let speedup = summary.speedup {
                Text("Typing would have taken \(String(format: "%.1f", speedup)) times as long. The difference, \(Self.duration(saved)), is time you got back.")
                    .font(.callout)
                    .foregroundStyle(.secondary)
            }
        }
    }

    // MARK: Apps

    private var apps: some View {
        VStack(alignment: .leading, spacing: 10) {
            SectionTitle("Where the words went")
            let top = summary.topApps.first?.words ?? 1
            VStack(spacing: 10) {
                ForEach(summary.topApps, id: \.bundleID) { app in
                    HStack(spacing: 10) {
                        if let icon = AppDirectory.icon(for: app.bundleID) {
                            Image(nsImage: icon).resizable().frame(width: 22, height: 22)
                        } else {
                            Image(systemName: "app.dashed").frame(width: 22, height: 22).foregroundStyle(.secondary)
                        }
                        Text(AppDirectory.name(for: app.bundleID))
                            .frame(width: 130, alignment: .leading)
                            .lineLimit(1)
                        GeometryReader { proxy in
                            Capsule()
                                .fill(.tertiary)
                                .frame(width: max(4, proxy.size.width * CGFloat(app.words) / CGFloat(top)))
                        }
                        .frame(height: 6)
                        Text(app.words.formatted(.number.locale(Self.locale)))
                            .monospacedDigit()
                            .foregroundStyle(.secondary)
                            .frame(width: 70, alignment: .trailing)
                    }
                }
            }
        }
    }

    // MARK: Facts

    private var facts: some View {
        VStack(alignment: .leading, spacing: 8) {
            Fact(symbol: "calendar", text: "Used on \(summary.activeDays) day\(summary.activeDays == 1 ? "" : "s")"
                 + (summary.streak > 1 ? ", the last \(summary.streak) in a row" : ""))
            if let longest = summary.longest {
                Fact(symbol: "timer", text: "Longest dictation: \(Self.duration(longest.seconds)), \(longest.words.formatted(.number.locale(Self.locale))) words")
            }
            if let wait = summary.averageWait {
                Fact(symbol: "bolt", text: "Text lands \(String(format: "%.1f", wait)) s after you let go, on average")
            }
            Fact(symbol: "book", text: "About \(max(1, summary.totalWords / 250).formatted(.number.locale(Self.locale))) pages of a book, at 250 words a page")
        }
        .font(.callout)
        .foregroundStyle(.secondary)
    }

    static func duration(_ seconds: Double) -> String {
        let formatter = DateComponentsFormatter()
        formatter.allowedUnits = seconds >= 3600 ? [.hour, .minute] : seconds >= 60 ? [.minute, .second] : [.second]
        formatter.unitsStyle = .abbreviated
        var calendar = Calendar.current
        calendar.locale = locale
        formatter.calendar = calendar
        return formatter.string(from: seconds) ?? "\(Int(seconds)) s"
    }
}

/// Words per day or per month, with every day named under its bar: the number of the day and
/// its initial (L M M G V S D, weekends lighter), and the month written where it starts.
/// Hovering a bar says what it holds.
private struct ActivityChart: View {
    enum Range: String, CaseIterable, Identifiable {
        case twoWeeks = "14 days"
        case month = "30 days"
        case allDays = "Every day"
        case months = "By month"
        var id: String { rawValue }
    }

    let summary: StatsSummary
    @State private var range: Range = .twoWeeks
    @State private var hovered: String?

    /// Italian initials, as asked: Sunday first, the way `Calendar` counts.
    private static let initials = ["D", "L", "M", "M", "G", "V", "S"]

    private var bars: [StatsSummary.Bar] {
        switch range {
        case .twoWeeks: return summary.dailyBars(last: 14)
        case .month: return summary.dailyBars(last: 30)
        case .allDays: return summary.dailyBars(last: nil)
        case .months: return summary.monthlyBars()
        }
    }

    private var isMonthly: Bool { range == .months }

    var body: some View {
        let bars = self.bars
        VStack(alignment: .leading, spacing: 12) {
            HStack(alignment: .firstTextBaseline) {
                VStack(alignment: .leading, spacing: 2) {
                    SectionTitle(isMonthly ? "Every month" : "Every day")
                    Text(spanCaption(bars))
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
                Spacer()
                Picker("Range", selection: $range.animation(.snappy)) {
                    ForEach(Range.allCases) { Text($0.rawValue).tag($0) }
                }
                .pickerStyle(.segmented)
                .labelsHidden()
                .fixedSize()
            }

            // Each bar is a category, not a point in time: every one gets its label, the last
            // (today) included, which a date axis kept dropping off its end.
            Chart(bars, id: \.start) { bar in
                BarMark(
                    x: .value("Day", key(bar.start)),
                    y: .value("Words", bar.words)
                )
                .foregroundStyle(style(for: bar))
                .cornerRadius(3)
                if hovered == key(bar.start) {
                    RuleMark(x: .value("Day", key(bar.start)))
                        .foregroundStyle(.clear)
                        .annotation(position: .top, spacing: 4,
                                    overflowResolution: .init(x: .fit(to: .chart), y: .disabled)) {
                            Bubble(bar: bar, monthly: isMonthly)
                        }
                }
            }
            .chartXSelection(value: $hovered)
            .chartXAxis { xAxis(bars) }
            .chartYAxis {
                AxisMarks(position: .leading, values: .automatic(desiredCount: 3)) { value in
                    AxisGridLine()
                    AxisValueLabel {
                        if let words = value.as(Int.self) { Text(Self.compact(words)) }
                    }
                }
            }
            .chartYScale(domain: .automatic(includesZero: true))
            .frame(height: 190)
            .environment(\.locale, StatsSettings.locale)
        }
    }

    /// The category a bar is filed under: its day, or its month.
    private func key(_ date: Date) -> String {
        let key = DictationStats.dayKey(date)
        return isMonthly ? String(key.prefix(7)) : key
    }

    private func style(for bar: StatsSummary.Bar) -> AnyShapeStyle {
        if hovered == key(bar.start) {
            return AnyShapeStyle(Color.accentColor.opacity(0.85))
        }
        if Calendar.current.isDate(bar.start, equalTo: Date(), toGranularity: isMonthly ? .month : .day) {
            return AnyShapeStyle(Color.accentColor)
        }
        return AnyShapeStyle(Color(nsColor: .tertiaryLabelColor))
    }

    @AxisContentBuilder
    private func xAxis(_ bars: [StatsSummary.Bar]) -> some AxisContent {
        let byKey = Dictionary(bars.map { (key($0.start), $0.start) }, uniquingKeysWith: { first, _ in first })
        if isMonthly {
            AxisMarks(values: bars.map { key($0.start) }) { value in
                AxisValueLabel(collisionResolution: .disabled) {
                    if let name = value.as(String.self), let date = byKey[name] {
                        VStack(spacing: 1) {
                            Text(date.formatted(.dateTime.month(.abbreviated).locale(StatsSettings.locale)))
                            Text(date.formatted(.dateTime.year(.twoDigits).locale(StatsSettings.locale)))
                                .foregroundStyle(.tertiary)
                        }
                        .font(.caption2)
                    }
                }
            }
        } else {
            // Every day while they fit; past a month only Mondays and the first of each month
            // are named, or the numbers run into each other.
            let crowded = bars.count > 31
            let calendar = Calendar.current
            let named = bars.map(\.start).filter { day in
                !crowded || calendar.component(.weekday, from: day) == 2 || calendar.component(.day, from: day) == 1
            }
            AxisMarks(values: named.map(key)) { value in
                AxisValueLabel(collisionResolution: .disabled) {
                    if let name = value.as(String.self), let day = byKey[name] {
                        DayLabel(day: day, first: day == bars.first?.start)
                    }
                }
            }
        }
    }

    private func spanCaption(_ bars: [StatsSummary.Bar]) -> String {
        guard let first = bars.first?.start, let last = bars.last?.start else { return "" }
        let locale = StatsSettings.locale
        if isMonthly {
            return "\(first.formatted(.dateTime.month(.wide).year().locale(locale))) – \(last.formatted(.dateTime.month(.wide).year().locale(locale)))"
        }
        let total = bars.reduce(0) { $0 + $1.words }
        return "\(first.formatted(.dateTime.day().month(.wide).locale(locale))) – \(last.formatted(.dateTime.day().month(.wide).year().locale(locale))) · \(total.formatted(.number.locale(locale))) words"
    }

    static func compact(_ words: Int) -> String {
        words >= 1000 ? "\(words / 1000)k" : "\(words)"
    }

    /// The number of the day, its initial under it, and on the first bar and on each first of
    /// the month the month's short name under both.
    private struct DayLabel: View {
        let day: Date
        let first: Bool

        var body: some View {
            let calendar = Calendar.current
            let weekday = calendar.component(.weekday, from: day)
            let weekend = weekday == 1 || weekday == 7
            let today = calendar.isDateInToday(day)
            VStack(spacing: 0) {
                Text("\(calendar.component(.day, from: day))")
                    .fontWeight(today ? .bold : .regular)
                    .foregroundStyle(today ? AnyShapeStyle(Color.accentColor) : AnyShapeStyle(.secondary))
                Text(ActivityChart.initials[weekday - 1])
                    .foregroundStyle(weekend ? AnyShapeStyle(Color.orange.opacity(0.8)) : AnyShapeStyle(.tertiary))
                if first || calendar.component(.day, from: day) == 1 {
                    Text(day.formatted(.dateTime.month(.abbreviated).locale(StatsSettings.locale)))
                        .fontWeight(.semibold)
                        .foregroundStyle(.secondary)
                } else {
                    Text(" ")
                }
            }
            .font(.system(size: 9.5))
            .monospacedDigit()
        }
    }

    /// What a bar holds, above it while the pointer is on it.
    private struct Bubble: View {
        let bar: StatsSummary.Bar
        let monthly: Bool

        var body: some View {
            let locale = StatsSettings.locale
            VStack(alignment: .leading, spacing: 2) {
                Text(monthly ? bar.start.formatted(.dateTime.month(.wide).year().locale(locale))
                             : bar.start.formatted(.dateTime.weekday(.wide).day().month(.wide).locale(locale)))
                    .font(.caption.weight(.semibold))
                Text(bar.words == 0 ? "Nothing dictated"
                     : "\(bar.words.formatted(.number.locale(locale))) words · \(StatsSettings.duration(bar.seconds)) speaking")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }
            .padding(.horizontal, 10)
            .padding(.vertical, 6)
            .background(.regularMaterial, in: .rect(cornerRadius: 8))
            .overlay(RoundedRectangle(cornerRadius: 8).strokeBorder(.separator))
        }
    }
}

private struct ComparisonRow: View {
    let label: String
    let value: String
    let fraction: Double
    let style: AnyShapeStyle

    var body: some View {
        HStack(spacing: 10) {
            Text(label)
                .frame(width: 70, alignment: .leading)
            GeometryReader { proxy in
                Capsule()
                    .fill(style)
                    .frame(width: max(6, proxy.size.width * CGFloat(min(1, fraction))))
            }
            .frame(height: 10)
            Text(value)
                .monospacedDigit()
                .foregroundStyle(.secondary)
                .frame(width: 80, alignment: .trailing)
        }
    }
}

private struct StatTile: View {
    let symbol: String
    let title: String
    let value: String
    let unit: String?
    let caption: String

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            Label(title, systemImage: symbol)
                .font(.subheadline.weight(.medium))
                .foregroundStyle(.secondary)
            HStack(alignment: .firstTextBaseline, spacing: 2) {
                Text(value)
                    .font(.system(size: 28, weight: .semibold, design: .rounded))
                    .tracking(-0.5)
                    .monospacedDigit()
                    .lineLimit(1)
                    .minimumScaleFactor(0.7)
                if let unit {
                    Text(unit).font(.title3.weight(.medium)).foregroundStyle(.secondary)
                }
            }
            Text(caption)
                .font(.caption)
                .foregroundStyle(.tertiary)
                .lineLimit(2)
        }
        .padding(14)
        .frame(maxWidth: .infinity, minHeight: 104, alignment: .topLeading)
        .background(.background.secondary, in: .rect(cornerRadius: 12))
    }
}

private struct SectionTitle: View {
    let text: String
    init(_ text: String) { self.text = text }

    var body: some View {
        Text(text).font(.headline)
    }
}

private struct Fact: View {
    let symbol: String
    let text: String

    var body: some View {
        Label {
            Text(text)
        } icon: {
            Image(systemName: symbol).frame(width: 18)
        }
    }
}
