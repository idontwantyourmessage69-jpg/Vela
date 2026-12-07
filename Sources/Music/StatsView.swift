import Charts
import SwiftUI

// MARK: - Filters

enum StatsPeriod: String, CaseIterable, Identifiable {
    case day = "Day"
    case week = "Week"
    case month = "Month"
    case year = "Year"
    case ytd = "YTD"
    case all = "All Time"
    var id: String { rawValue }
}

enum StatsSource: String, CaseIterable, Identifiable {
    case all = "All Songs"
    case liked = "Liked Songs"
    case youtube = "Saved from YouTube"
    case files = "My Own Files"
    var id: String { rawValue }
}

/// A span of time being looked at, plus its label ("This Week", "March 2026", …).
struct StatsRange {
    let start: Date
    let end: Date
    let label: String
}

// MARK: - Crunching the numbers

/// Everything the Stats tab shows for one period + filter, computed from the listening history.
struct StatsReport {
    struct Bucket: Identifiable {
        let id: Int
        let label: String
        let minutes: Double
    }

    struct Ranked: Identifiable {
        let id: String
        let title: String
        let subtitle: String
        let plays: Int
        let seconds: Double
        let track: Track?
    }

    let seconds: Double
    let plays: Int
    let skips: Int
    let songCount: Int
    let artistCount: Int
    let dailyAverage: Double
    let buckets: [Bucket]
    let axisLabels: [String]
    let topSongs: [Ranked]
    let topArtists: [Ranked]
    let topAlbums: [Ranked]
    let hours: [Bucket]
    let weekdays: [Bucket]
    let newSongs: [Ranked]
    let peakDay: (date: Date, seconds: Double)?
    let isEmpty: Bool

    var skipRate: Double? {
        plays + skips == 0 ? nil : Double(skips) / Double(plays + skips)
    }

    init(events allEvents: [PlayEvent], library: MusicLibrary, range: StatsRange, period: StatsPeriod, source: StatsSource) {
        let calendar = Calendar.current
        let filtered = StatsReport.filter(allEvents, library: library, source: source)
        let events = filtered.filter { $0.start >= range.start && $0.start < range.end }
        isEmpty = events.isEmpty

        seconds = events.reduce(0) { $0 + $1.seconds }
        plays = events.filter(\.countsAsPlay).count
        skips = events.filter(\.skipped).count
        songCount = Set(events.filter(\.countsAsPlay).map(\.trackID)).count
        artistCount = Set(events.map { StatsReport.info(for: $0, library: library).artist.lowercased() }).count

        let elapsedEnd = min(range.end, Date())
        let days = max(1, calendar.dateComponents([.day], from: calendar.startOfDay(for: range.start), to: elapsedEnd).day ?? 1)
        dailyAverage = seconds / Double(max(days, 1))

        // Listening over the period.
        let built = StatsReport.timeline(events, range: range, period: period, calendar: calendar, firstEvent: filtered.map(\.start).min())
        buckets = built.buckets
        axisLabels = built.axis

        // Top lists.
        topSongs = Dictionary(grouping: events, by: \.trackID).map { id, group in
            let info = StatsReport.info(for: group[0], library: library)
            return Ranked(id: id.uuidString, title: info.title, subtitle: info.artist,
                          plays: group.filter(\.countsAsPlay).count,
                          seconds: group.reduce(0) { $0 + $1.seconds }, track: library.track(id))
        }
        .filter { $0.plays > 0 }
        .sorted { ($0.plays, $0.seconds) > ($1.plays, $1.seconds) }

        topArtists = Dictionary(grouping: events) { StatsReport.info(for: $0, library: library).artist }
            .map { artist, group in
                let songs = Set(group.map(\.trackID)).count
                return Ranked(id: artist, title: artist, subtitle: "\(songs) song\(songs == 1 ? "" : "s")",
                              plays: group.filter(\.countsAsPlay).count,
                              seconds: group.reduce(0) { $0 + $1.seconds }, track: nil)
            }
            .filter { $0.plays > 0 }
            .sorted { ($0.plays, $0.seconds) > ($1.plays, $1.seconds) }

        topAlbums = Dictionary(grouping: events.filter { StatsReport.info(for: $0, library: library).album != "Unknown Album" }) {
            let info = StatsReport.info(for: $0, library: library)
            return info.album + "\u{1F}" + info.artist
        }
        .map { key, group in
            let info = StatsReport.info(for: group[0], library: library)
            return Ranked(id: key, title: info.album, subtitle: info.artist,
                          plays: group.filter(\.countsAsPlay).count,
                          seconds: group.reduce(0) { $0 + $1.seconds }, track: library.track(group[0].trackID))
        }
        .filter { $0.plays > 0 }
        .sorted { ($0.plays, $0.seconds) > ($1.plays, $1.seconds) }

        // When you listen.
        let hourFormatter = DateFormatter()
        hourFormatter.dateFormat = "ha"
        hours = (0..<24).map { hour in
            let total = events.filter { calendar.component(.hour, from: $0.start) == hour }.reduce(0) { $0 + $1.seconds }
            let label = hourFormatter.string(from: calendar.date(bySettingHour: hour, minute: 0, second: 0, of: Date()) ?? Date()).lowercased()
            return Bucket(id: hour, label: label, minutes: total / 60)
        }
        let symbols = calendar.shortWeekdaySymbols
        let first = calendar.firstWeekday - 1
        weekdays = (0..<7).map { i in
            let weekday = (first + i) % 7
            let total = events.filter { calendar.component(.weekday, from: $0.start) - 1 == weekday }.reduce(0) { $0 + $1.seconds }
            return Bucket(id: i, label: symbols[weekday], minutes: total / 60)
        }

        // Songs first heard in this period.
        var firstHeard: [UUID: Date] = [:]
        for event in filtered where event.countsAsPlay {
            if let seen = firstHeard[event.trackID], seen <= event.start { continue }
            firstHeard[event.trackID] = event.start
        }
        newSongs = topSongs.filter { ranked in
            guard let id = UUID(uuidString: ranked.id), let first = firstHeard[id] else { return false }
            return first >= range.start && first < range.end
        }

        // Biggest day.
        let byDay = Dictionary(grouping: events) { calendar.startOfDay(for: $0.start) }
            .mapValues { $0.reduce(0) { $0 + $1.seconds } }
        if let best = byDay.max(by: { $0.value < $1.value }) {
            peakDay = (date: best.key, seconds: best.value)
        } else {
            peakDay = nil
        }
    }

    static func filter(_ events: [PlayEvent], library: MusicLibrary, source: StatsSource) -> [PlayEvent] {
        switch source {
        case .all: return events
        case .liked: return events.filter { library.track($0.trackID)?.isLiked ?? false }
        case .youtube: return events.filter(\.fromYouTube)
        case .files: return events.filter { !$0.fromYouTube }
        }
    }

    /// The song's current details if it's still in the library, else the snapshot taken at the time.
    static func info(for event: PlayEvent, library: MusicLibrary) -> (title: String, artist: String, album: String) {
        if let track = library.track(event.trackID) { return (track.title, track.artist, track.album) }
        return (event.title, event.artist, event.album)
    }

    private static func timeline(_ events: [PlayEvent], range: StatsRange, period: StatsPeriod, calendar: Calendar,
                                 firstEvent: Date?) -> (buckets: [Bucket], axis: [String]) {
        func minutes(_ from: Date, _ to: Date) -> Double {
            events.filter { $0.start >= from && $0.start < to }.reduce(0) { $0 + $1.seconds } / 60
        }
        let formatter = DateFormatter()
        var buckets: [Bucket] = []

        switch period {
        case .day:
            formatter.dateFormat = "ha"
            for hour in 0..<24 {
                let from = calendar.date(byAdding: .hour, value: hour, to: range.start) ?? range.start
                let to = calendar.date(byAdding: .hour, value: 1, to: from) ?? from
                buckets.append(Bucket(id: hour, label: formatter.string(from: from).lowercased(), minutes: minutes(from, to)))
            }
            let axis = buckets.enumerated().filter { $0.offset % 6 == 0 }.map(\.element.label)
            return (buckets, axis)

        case .week:
            formatter.dateFormat = "EEE"
            for day in 0..<7 {
                let from = calendar.date(byAdding: .day, value: day, to: range.start) ?? range.start
                let to = calendar.date(byAdding: .day, value: 1, to: from) ?? from
                buckets.append(Bucket(id: day, label: formatter.string(from: from), minutes: minutes(from, to)))
            }
            return (buckets, buckets.map(\.label))

        case .month:
            let count = calendar.range(of: .day, in: .month, for: range.start)?.count ?? 30
            for day in 0..<count {
                let from = calendar.date(byAdding: .day, value: day, to: range.start) ?? range.start
                let to = calendar.date(byAdding: .day, value: 1, to: from) ?? from
                buckets.append(Bucket(id: day, label: "\(day + 1)", minutes: minutes(from, to)))
            }
            let axis = buckets.filter { [1, 8, 15, 22, 29].contains($0.id + 1) }.map(\.label)
            return (buckets, axis)

        case .year, .ytd:
            formatter.dateFormat = "MMM"
            let months = period == .ytd ? (calendar.dateComponents([.month], from: range.start, to: range.end).month ?? 0) + 1 : 12
            for month in 0..<min(12, max(1, months)) {
                let from = calendar.date(byAdding: .month, value: month, to: range.start) ?? range.start
                let to = min(calendar.date(byAdding: .month, value: 1, to: from) ?? from, range.end)
                buckets.append(Bucket(id: month, label: formatter.string(from: from), minutes: minutes(from, to)))
            }
            let axis = buckets.filter { $0.id % 3 == 0 }.map(\.label)
            return (buckets, axis)

        case .all:
            let start = calendar.dateInterval(of: .month, for: firstEvent ?? Date())?.start ?? Date()
            let monthCount = (calendar.dateComponents([.month], from: start, to: Date()).month ?? 0) + 1
            if monthCount > 24 {
                formatter.dateFormat = "yyyy"
                let firstYear = calendar.component(.year, from: start)
                let lastYear = calendar.component(.year, from: Date())
                for year in firstYear...lastYear {
                    let from = calendar.date(from: DateComponents(year: year, month: 1, day: 1)) ?? start
                    let to = calendar.date(byAdding: .year, value: 1, to: from) ?? from
                    buckets.append(Bucket(id: year, label: String(year), minutes: minutes(from, to)))
                }
                return (buckets, buckets.map(\.label))
            }
            formatter.dateFormat = "MMM yy"
            for month in 0..<monthCount {
                let from = calendar.date(byAdding: .month, value: month, to: start) ?? start
                let to = calendar.date(byAdding: .month, value: 1, to: from) ?? from
                buckets.append(Bucket(id: month, label: formatter.string(from: from), minutes: minutes(from, to)))
            }
            let step = max(1, monthCount / 4)
            let axis = buckets.filter { $0.id % step == 0 }.map(\.label)
            return (buckets, axis)
        }
    }

    /// Days in a row with at least one play: (current, longest). Current counts today or yesterday as live.
    static func streaks(_ events: [PlayEvent]) -> (current: Int, longest: Int) {
        let calendar = Calendar.current
        let days = Set(events.filter(\.countsAsPlay).map { calendar.startOfDay(for: $0.start) }).sorted()
        guard !days.isEmpty else { return (0, 0) }
        var longest = 1
        var run = 1
        for i in 1..<max(days.count, 1) where days.count > 1 {
            let gap = calendar.dateComponents([.day], from: days[i - 1], to: days[i]).day ?? 0
            run = gap == 1 ? run + 1 : 1
            longest = max(longest, run)
        }
        let today = calendar.startOfDay(for: Date())
        guard let last = days.last,
              let sinceLast = calendar.dateComponents([.day], from: last, to: today).day, sinceLast <= 1 else {
            return (0, longest)
        }
        var current = 1
        var i = days.count - 1
        while i > 0, calendar.dateComponents([.day], from: days[i - 1], to: days[i]).day == 1 {
            current += 1
            i -= 1
        }
        return (current, longest)
    }
}

// MARK: - Periods

enum StatsCalendar {
    static func range(_ period: StatsPeriod, offset: Int, now: Date = Date()) -> StatsRange {
        let calendar = Calendar.current
        let formatter = DateFormatter()

        switch period {
        case .day:
            let start = calendar.date(byAdding: .day, value: offset, to: calendar.startOfDay(for: now)) ?? now
            let end = calendar.date(byAdding: .day, value: 1, to: start) ?? now
            formatter.dateFormat = "EEEE, MMM d"
            let label = offset == 0 ? "Today" : offset == -1 ? "Yesterday" : formatter.string(from: start)
            return StatsRange(start: start, end: end, label: label)

        case .week:
            let base = calendar.date(byAdding: .weekOfYear, value: offset, to: now) ?? now
            let interval = calendar.dateInterval(of: .weekOfYear, for: base) ?? DateInterval(start: base, duration: 604_800)
            formatter.dateFormat = "MMM d"
            let last = calendar.date(byAdding: .day, value: -1, to: interval.end) ?? interval.end
            let label = offset == 0 ? "This Week" : offset == -1 ? "Last Week"
                : "\(formatter.string(from: interval.start)) \u{2013} \(formatter.string(from: last))"
            return StatsRange(start: interval.start, end: interval.end, label: label)

        case .month:
            let base = calendar.date(byAdding: .month, value: offset, to: now) ?? now
            let interval = calendar.dateInterval(of: .month, for: base) ?? DateInterval(start: base, duration: 2_592_000)
            formatter.dateFormat = "MMMM yyyy"
            let label = offset == 0 ? "This Month" : offset == -1 ? "Last Month" : formatter.string(from: interval.start)
            return StatsRange(start: interval.start, end: interval.end, label: label)

        case .year:
            let base = calendar.date(byAdding: .year, value: offset, to: now) ?? now
            let interval = calendar.dateInterval(of: .year, for: base) ?? DateInterval(start: base, duration: 31_536_000)
            return StatsRange(start: interval.start, end: interval.end, label: offset == 0 ? "This Year" : String(calendar.component(.year, from: base)))

        case .ytd:
            // Same stretch of the year: Jan 1 to today's date (in earlier years, the same date).
            let base = calendar.date(byAdding: .year, value: offset, to: now) ?? now
            let start = calendar.dateInterval(of: .year, for: base)?.start ?? base
            let end = calendar.date(byAdding: .day, value: 1, to: calendar.startOfDay(for: base)) ?? base
            formatter.dateFormat = "MMM d"
            let label = offset == 0 ? "Year to Date"
                : "\(calendar.component(.year, from: base)) to \(formatter.string(from: base))"
            return StatsRange(start: start, end: end, label: label)

        case .all:
            return StatsRange(start: .distantPast, end: .distantFuture, label: "All Time")
        }
    }
}

enum StatsFormat {
    static func duration(_ seconds: Double) -> String {
        let minutes = Int(seconds / 60)
        if minutes < 1 { return seconds > 0 ? "<1m" : "0m" }
        let hours = minutes / 60
        return hours > 0 ? "\(hours)h \(minutes % 60)m" : "\(minutes)m"
    }

    static func minutes(_ value: Double) -> String {
        duration(value * 60)
    }
}

// MARK: - The tab

struct StatsView: View {
    @EnvironmentObject private var library: MusicLibrary
    @EnvironmentObject private var history: ListeningHistory
    @EnvironmentObject private var player: PlayerController
    @AppStorage("statsPeriod") private var period: StatsPeriod = .week
    @AppStorage("statsSource") private var source: StatsSource = .all
    @State private var offset = 0
    @State private var showMoreTop = false
    @State private var confirmClear = false
    @State private var recap: RecapRequest?
    @AppStorage("monthlyReminder") private var monthlyReminder = false

    var body: some View {
        let range = StatsCalendar.range(period, offset: offset)
        let report = StatsReport(events: history.events, library: library, range: range, period: period, source: source)
        let previous: StatsReport? = period == .all ? nil : StatsReport(
            events: history.events, library: library,
            range: StatsCalendar.range(period, offset: offset - 1), period: period, source: source
        )

        ScrollView {
            VStack(spacing: 16) {
                header(range, report: report)
                RecapBanners { recap = $0 }
                GoalCard()
                StreakCard(events: StatsReport.filter(history.events, library: library, source: source))
                periodPicker
                navigator(range)

                if report.isEmpty {
                    emptyCard
                } else {
                    tiles(report, previous: previous)
                    listeningChart(report)
                    topList("Top Songs", symbol: "music.note", items: report.topSongs)
                    topList("Top Artists", symbol: "music.mic", items: report.topArtists)
                    if !report.topAlbums.isEmpty {
                        topList("Top Albums", symbol: "square.stack", items: report.topAlbums)
                    }
                    whenYouListen(report)
                    highlights(report)
                }
                CupCard()
                DuelsCard()
                MoodRingCard(events: StatsReport.filter(history.events, library: library, source: source))
                MoodMapCard(events: StatsReport.filter(history.events, library: library, source: source))
                AchievementsCard()
                libraryCard
            }
            .padding(16)
            // Room to scroll the last card clear of the mini player.
            .padding(.bottom, 96)
        }
        .navigationBarTitleDisplayMode(.inline)
        .onChange(of: period) { _ in offset = 0 }
        .onReceive(NotificationRouter.shared.$openMonthlyRecap) { open in
            guard open else { return }
            NotificationRouter.shared.openMonthlyRecap = false
            recap = RecapRequest(range: StatsCalendar.range(.month, offset: -1),
                                 previousRange: StatsCalendar.range(.month, offset: -2), period: .month, source: .all)
        }
        .fullScreenCover(item: $recap) { request in
            RecapView(range: request.range, previousRange: request.previousRange,
                      period: request.period, source: request.source)
        }
        .toolbar {
            ToolbarItem(placement: .navigationBarTrailing) {
                Menu {
                    Picker("Songs", selection: $source) {
                        ForEach(StatsSource.allCases) { Text($0.rawValue).tag($0) }
                    }
                    Divider()
                    Button {
                        if monthlyReminder {
                            RecapReminder.disable()
                            monthlyReminder = false
                        } else {
                            Task {
                                monthlyReminder = await RecapReminder.enable()
                                RecapReminder.refresh(history: history, library: library)
                            }
                        }
                    } label: {
                        Label(monthlyReminder ? "Monthly Recap Reminder: On" : "Monthly Recap Reminder: Off",
                              systemImage: monthlyReminder ? "bell.fill" : "bell.slash")
                    }
                    Divider()
                    Button(role: .destructive) { confirmClear = true } label: {
                        Label("Clear Listening History", systemImage: "trash")
                    }
                } label: {
                    Image(systemName: source == .all ? "line.3.horizontal.decrease.circle" : "line.3.horizontal.decrease.circle.fill")
                }
            }
        }
        .confirmationDialog("Clear all listening history?", isPresented: $confirmClear, titleVisibility: .visible) {
            Button("Clear History", role: .destructive) { history.clearAll() }
        } message: {
            Text("Your songs stay; only the play counts and listening times behind these stats are deleted.")
        }
    }

    // MARK: Title + Recap

    private func header(_ range: StatsRange, report: StatsReport) -> some View {
        HStack(alignment: .center, spacing: 12) {
            Text("Stats")
                .font(.largeTitle.bold())
            Button {
                recap = RecapRequest(range: range,
                                     previousRange: period == .all ? nil : StatsCalendar.range(period, offset: offset - 1),
                                     period: period, source: source)
            } label: {
                HStack(spacing: 6) {
                    Image(systemName: "play.fill")
                    Text("Recap")
                }
                .font(.subheadline.weight(.bold))
                .foregroundStyle(.white)
                .padding(.horizontal, 14)
                .padding(.vertical, 8)
                .background(
                    LinearGradient(colors: [.watchAccent, .listenAccent], startPoint: .leading, endPoint: .trailing),
                    in: Capsule()
                )
            }
            .buttonStyle(.plain)
            .disabled(report.isEmpty)
            .opacity(report.isEmpty ? 0.4 : 1)
            .accessibilityLabel("Play your \(range.label) recap")
            Spacer()
        }
    }

    // MARK: Period controls

    private var periodPicker: some View {
        ScrollView(.horizontal, showsIndicators: false) {
            HStack(spacing: 8) {
                ForEach(StatsPeriod.allCases) { option in
                    Button {
                        withAnimation(.easeInOut(duration: 0.2)) { period = option }
                    } label: {
                        Text(option.rawValue)
                            .font(.subheadline.weight(.semibold))
                            .padding(.horizontal, 14)
                            .padding(.vertical, 7)
                            .foregroundStyle(period == option ? Color.black : Color.primary)
                            .background(period == option ? Color.listenAccent : Color(white: 0.14), in: Capsule())
                    }
                    .buttonStyle(.plain)
                }
            }
        }
    }

    private func navigator(_ range: StatsRange) -> some View {
        HStack {
            Button { offset -= 1 } label: {
                Image(systemName: "chevron.left").frame(width: 36, height: 36)
            }
            .disabled(period == .all)
            Spacer()
            VStack(spacing: 2) {
                Text(range.label).font(.headline)
                if source != .all {
                    Text(source.rawValue).font(.caption).foregroundStyle(.secondary)
                }
            }
            Spacer()
            Button { offset += 1 } label: {
                Image(systemName: "chevron.right").frame(width: 36, height: 36)
            }
            .disabled(period == .all || offset >= 0)
        }
        .buttonStyle(.borderless)
    }

    private var emptyCard: some View {
        StatsCard {
            VStack(spacing: 10) {
                Image(systemName: "chart.bar.xaxis")
                    .font(.system(size: 36))
                    .foregroundStyle(Color.listenAccent)
                Text(history.events.isEmpty ? "No listening yet" : "Nothing played in this period")
                    .font(.headline)
                Text(history.events.isEmpty
                     ? "Play some music and your stats will build up here."
                     : "Try another period, or switch the song filter back to All Songs.")
                    .font(.subheadline)
                    .foregroundStyle(.secondary)
                    .multilineTextAlignment(.center)
            }
            .frame(maxWidth: .infinity)
            .padding(.vertical, 16)
        }
    }

    // MARK: Headline numbers

    private func tiles(_ report: StatsReport, previous: StatsReport?) -> some View {
        let compareLabel = "vs previous"
        return LazyVGrid(columns: [GridItem(.flexible(), spacing: 12), GridItem(.flexible(), spacing: 12)], spacing: 12) {
            StatTile(title: "Listening Time", value: StatsFormat.duration(report.seconds),
                     change: change(report.seconds, previous?.seconds), compareLabel: compareLabel)
            StatTile(title: "Plays", value: "\(report.plays)",
                     change: change(Double(report.plays), previous.map { Double($0.plays) }), compareLabel: compareLabel)
            StatTile(title: "Songs", value: "\(report.songCount)",
                     change: change(Double(report.songCount), previous.map { Double($0.songCount) }), compareLabel: compareLabel)
            StatTile(title: "Artists", value: "\(report.artistCount)",
                     change: change(Double(report.artistCount), previous.map { Double($0.artistCount) }), compareLabel: compareLabel)
            StatTile(title: period == .day ? "Per Hour Listened" : "Daily Average",
                     value: period == .day
                        ? StatsFormat.duration(report.seconds / Double(max(1, report.hours.filter { $0.minutes > 0 }.count)))
                        : StatsFormat.duration(report.dailyAverage),
                     change: nil, compareLabel: compareLabel)
            StatTile(title: "Skipped", value: report.skipRate.map { "\(Int(($0 * 100).rounded()))%" } ?? "\u{2013}",
                     change: nil, compareLabel: compareLabel,
                     caption: "\(report.skips) skip\(report.skips == 1 ? "" : "s")")
        }
    }

    private func change(_ now: Double, _ before: Double?) -> Double? {
        guard let before, before > 0 else { return nil }
        return (now - before) / before
    }

    // MARK: Charts

    private func listeningChart(_ report: StatsReport) -> some View {
        StatsCard(title: "Listening Time", trailing: StatsFormat.duration(report.seconds)) {
            BucketChart(buckets: report.buckets, axisLabels: report.axisLabels, height: 180)
        }
    }

    private func whenYouListen(_ report: StatsReport) -> some View {
        let topHour = report.hours.max(by: { $0.minutes < $1.minutes })
        let topDay = report.weekdays.max(by: { $0.minutes < $1.minutes })
        return StatsCard(title: "When You Listen") {
            VStack(alignment: .leading, spacing: 14) {
                ListeningClock(hours: report.hours)
                if let topHour, topHour.minutes > 0 {
                    Text("Your busiest hour: **\(topHour.label)**")
                        .font(.subheadline)
                        .foregroundStyle(.secondary)
                }
                if period != .day {
                    Divider()
                    if let topDay, topDay.minutes > 0 {
                        Text("Your biggest day of the week: **\(topDay.label)**")
                            .font(.subheadline)
                            .foregroundStyle(.secondary)
                    }
                    BucketChart(buckets: report.weekdays, axisLabels: report.weekdays.map(\.label), height: 110)
                }
            }
        }
    }

    // MARK: Top lists

    private func topList(_ title: String, symbol: String, items: [StatsReport.Ranked]) -> some View {
        let shown = Array(items.prefix(showMoreTop ? 10 : 5))
        let maxPlays = max(1, items.first?.plays ?? 1)
        return StatsCard(title: title, trailing: items.count > 5 ? (showMoreTop ? "Top 10" : "Top 5") : nil) {
            VStack(spacing: 12) {
                ForEach(Array(shown.enumerated()), id: \.element.id) { rank, item in
                    Button {
                        if let track = item.track, symbol == "music.note" { player.play([track]) }
                    } label: {
                        HStack(spacing: 12) {
                            Text("\(rank + 1)")
                                .font(.subheadline.monospacedDigit().weight(.semibold))
                                .foregroundStyle(.secondary)
                                .frame(width: 20)
                            VStack(alignment: .leading, spacing: 5) {
                                HStack {
                                    VStack(alignment: .leading, spacing: 1) {
                                        Text(item.title).lineLimit(1)
                                        Text(item.subtitle).font(.caption).foregroundStyle(.secondary).lineLimit(1)
                                    }
                                    Spacer(minLength: 8)
                                    VStack(alignment: .trailing, spacing: 1) {
                                        Text("\(item.plays) play\(item.plays == 1 ? "" : "s")")
                                            .font(.subheadline.monospacedDigit())
                                        Text(StatsFormat.duration(item.seconds))
                                            .font(.caption.monospacedDigit())
                                            .foregroundStyle(.secondary)
                                    }
                                }
                                GeometryReader { geo in
                                    Capsule()
                                        .fill(Color.listenAccent)
                                        .frame(width: max(4, geo.size.width * CGFloat(item.plays) / CGFloat(maxPlays)), height: 4)
                                }
                                .frame(height: 4)
                            }
                        }
                        .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                }
                if items.count > 5 {
                    Button(showMoreTop ? "Show Top 5" : "Show Top 10") {
                        withAnimation { showMoreTop.toggle() }
                    }
                    .font(.subheadline.weight(.semibold))
                    .frame(maxWidth: .infinity, alignment: .leading)
                }
            }
        }
    }

    // MARK: Highlights

    private func highlights(_ report: StatsReport) -> some View {
        let dayFormatter = DateFormatter()
        dayFormatter.dateFormat = "EEE, MMM d"
        return StatsCard(title: "Highlights") {
            VStack(alignment: .leading, spacing: 12) {
                if let peak = report.peakDay, period != .day {
                    HighlightRow(symbol: "calendar",
                                 text: "Biggest day: **\(dayFormatter.string(from: peak.date))**",
                                 detail: StatsFormat.duration(peak.seconds))
                }
                HighlightRow(symbol: "sparkles",
                             text: report.newSongs.isEmpty
                                ? "No new songs discovered"
                                : "**\(report.newSongs.count)** new song\(report.newSongs.count == 1 ? "" : "s") discovered",
                             detail: report.newSongs.prefix(3).map(\.title).joined(separator: ", "))
            }
        }
    }

    // MARK: Library

    private var libraryCard: some View {
        let tracks = library.tracks
        let totalSeconds = tracks.reduce(0) { $0 + $1.duration }
        let fromYouTube = tracks.filter(\.isFromYouTube).count
        return StatsCard(title: "Your Library") {
            LazyVGrid(columns: [GridItem(.flexible()), GridItem(.flexible()), GridItem(.flexible())], spacing: 14) {
                MiniStat(value: "\(tracks.count)", label: "Songs")
                MiniStat(value: StatsFormat.duration(totalSeconds), label: "Of Music")
                MiniStat(value: "\(library.albums.count)", label: "Albums")
                MiniStat(value: "\(tracks.filter(\.isLiked).count)", label: "Liked")
                MiniStat(value: "\(fromYouTube)", label: "From YouTube")
                MiniStat(value: "\(library.playlists.count)", label: "Playlists")
            }
        }
    }
}

// MARK: - Pieces

/// A rounded card with an optional title row.
struct StatsCard<Content: View>: View {
    var title: String? = nil
    var trailing: String? = nil
    @ViewBuilder let content: Content

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            if let title {
                HStack {
                    Text(title).font(.headline)
                    Spacer()
                    if let trailing {
                        Text(trailing)
                            .font(.subheadline.monospacedDigit())
                            .foregroundStyle(.secondary)
                    }
                }
            }
            content
        }
        .padding(16)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(Color(white: 0.09), in: RoundedRectangle(cornerRadius: 16, style: .continuous))
    }
}

/// A headline number with its change against the previous period (arrow + words, not colour alone).
struct StatTile: View {
    let title: String
    let value: String
    let change: Double?
    let compareLabel: String
    var caption: String? = nil

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            Text(title)
                .font(.caption.weight(.semibold))
                .foregroundStyle(.secondary)
                .textCase(.uppercase)
            Text(value)
                .font(.title2.weight(.bold).monospacedDigit())
                .lineLimit(1)
                .minimumScaleFactor(0.7)
            if let change {
                let up = change >= 0
                HStack(spacing: 3) {
                    Image(systemName: up ? "arrow.up.right" : "arrow.down.right")
                    Text("\(Int((abs(change) * 100).rounded()))% \(compareLabel)")
                }
                .font(.caption.weight(.medium))
                .foregroundStyle(up ? Color.green : Color.orange)
            } else if let caption {
                Text(caption).font(.caption).foregroundStyle(.secondary)
            } else {
                Text(" ").font(.caption)
            }
        }
        .padding(14)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(Color(white: 0.09), in: RoundedRectangle(cornerRadius: 14, style: .continuous))
    }
}

/// Single-measure bar chart (minutes per bucket). Touch and drag to read exact values.
struct BucketChart: View {
    let buckets: [StatsReport.Bucket]
    let axisLabels: [String]
    let height: CGFloat
    @State private var selected: String?

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            Text(readout)
                .font(.caption.monospacedDigit())
                .foregroundStyle(.secondary)
                .frame(height: 14)
            Chart(buckets) { bucket in
                BarMark(
                    x: .value("Time", bucket.label),
                    y: .value("Minutes", bucket.minutes)
                )
                .cornerRadius(4)
                .foregroundStyle(selected == nil || selected == bucket.label
                                 ? Color.listenAccent
                                 : Color.listenAccent.opacity(0.3))
            }
            .chartXAxis {
                AxisMarks(values: axisLabels) { _ in
                    AxisValueLabel()
                }
            }
            .chartYAxis {
                AxisMarks(position: .leading, values: .automatic(desiredCount: 3)) { value in
                    AxisGridLine().foregroundStyle(Color.white.opacity(0.08))
                    AxisValueLabel {
                        if let minutes = value.as(Double.self) { Text(StatsFormat.minutes(minutes)) }
                    }
                }
            }
            .chartOverlay { proxy in
                GeometryReader { geo in
                    Rectangle()
                        .fill(Color.clear)
                        .contentShape(Rectangle())
                        // Tap a bar to read it (tap it again to clear). Only a tap: no drag gesture,
                        // so swiping across a chart always scrolls the page.
                        .onTapGesture(coordinateSpace: .local) { location in
                            let label = label(at: location, proxy: proxy, geo: geo)
                            selected = (label == selected) ? nil : label
                        }
                }
            }
            .frame(height: height)
        }
    }

    private var readout: String {
        guard let selected, let bucket = buckets.first(where: { $0.label == selected }) else {
            return "Tap a bar for details"
        }
        return "\(bucket.label): \(StatsFormat.minutes(bucket.minutes))"
    }

    private func label(at location: CGPoint, proxy: ChartProxy, geo: GeometryProxy) -> String? {
        let origin = geo[proxy.plotAreaFrame].origin
        return proxy.value(atX: location.x - origin.x, as: String.self)
    }
}

struct HighlightRow: View {
    let symbol: String
    let text: String
    let detail: String

    var body: some View {
        HStack(alignment: .top, spacing: 12) {
            Image(systemName: symbol)
                .font(.body)
                .foregroundStyle(Color.listenAccent)
                .frame(width: 24)
            VStack(alignment: .leading, spacing: 2) {
                Text(.init(text))
                if !detail.isEmpty {
                    Text(detail).font(.caption).foregroundStyle(.secondary).lineLimit(2)
                }
            }
        }
    }
}

struct MiniStat: View {
    let value: String
    let label: String

    var body: some View {
        VStack(spacing: 2) {
            Text(value)
                .font(.headline.monospacedDigit())
                .lineLimit(1)
                .minimumScaleFactor(0.7)
            Text(label)
                .font(.caption)
                .foregroundStyle(.secondary)
        }
        .frame(maxWidth: .infinity)
    }
}
