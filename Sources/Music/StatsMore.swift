import Charts
import SwiftUI
import UserNotifications

// MARK: - Streaks

/// Days in a row with music: the current streak, the record, and the last five weeks as a calendar.
struct StreakCard: View {
    let events: [PlayEvent]

    var body: some View {
        let calendar = Calendar.current
        let streak = StatsReport.streaks(events)
        let playedDays = Set(events.filter(\.countsAsPlay).map { calendar.startOfDay(for: $0.start) })
        let today = calendar.startOfDay(for: Date())
        let playedToday = playedDays.contains(today)
        // 5 weeks ending this week, starting on the calendar's first weekday.
        let thisWeek = calendar.dateInterval(of: .weekOfYear, for: today)?.start ?? today
        let start = calendar.date(byAdding: .day, value: -28, to: thisWeek) ?? thisWeek
        let days = (0..<35).compactMap { calendar.date(byAdding: .day, value: $0, to: start) }

        StatsCard(title: "Streak") {
            HStack(alignment: .center, spacing: 16) {
                VStack(spacing: 2) {
                    Image(systemName: "flame.fill")
                        .font(.system(size: 30))
                        .foregroundStyle(streak.current > 0 ? Color.orange : Color.secondary)
                    Text("\(streak.current)")
                        .font(.system(size: 34, weight: .bold, design: .rounded).monospacedDigit())
                    Text(streak.current == 1 ? "day" : "days")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
                .frame(width: 76)

                VStack(alignment: .leading, spacing: 8) {
                    LazyVGrid(columns: Array(repeating: GridItem(.flexible(), spacing: 5), count: 7), spacing: 5) {
                        ForEach(days, id: \.self) { day in
                            let played = playedDays.contains(day)
                            RoundedRectangle(cornerRadius: 4, style: .continuous)
                                .fill(played ? Color.listenAccent : Color.white.opacity(day > today ? 0.03 : 0.08))
                                .frame(height: 16)
                                .overlay(
                                    RoundedRectangle(cornerRadius: 4, style: .continuous)
                                        .strokeBorder(day == today ? Color.white.opacity(0.7) : Color.clear, lineWidth: 1.5)
                                )
                                .accessibilityLabel(Text(day, style: .date) + Text(played ? ", played" : ", no music"))
                        }
                    }
                    Text(caption(streak: streak, playedToday: playedToday))
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
            }
        }
    }

    private func caption(streak: (current: Int, longest: Int), playedToday: Bool) -> String {
        let record = "Longest: \(streak.longest) day\(streak.longest == 1 ? "" : "s")."
        if streak.current == 0 { return "Play something today to start a streak. " + record }
        if !playedToday { return "Play something today to keep it going. " + record }
        if streak.current >= streak.longest && streak.longest > 1 { return "That's your best streak yet." }
        return record
    }
}

// MARK: - Time of day

/// Your listening around the clock, and what that says about you.
struct ListeningClock: View {
    let hours: [StatsReport.Bucket]

    struct Personality {
        let name: String
        let symbol: String
        let share: Double
        let phrase: String
    }

    static func personality(_ hours: [StatsReport.Bucket]) -> Personality? {
        var byHour = [Int: Double]()
        for bucket in hours { byHour[bucket.id, default: 0] += Double(bucket.minutes) }
        let total: Double = byHour.values.reduce(0, +)
        guard total > 0 else { return nil }
        func share(_ range: [Int]) -> Double {
            var sum = 0.0
            for hour in range { sum += byHour[hour] ?? 0 }
            return sum / total
        }
        let options = [
            Personality(name: "Early bird", symbol: "sunrise.fill", share: share(Array(5..<10)), phrase: "before 10 am"),
            Personality(name: "Daytime listener", symbol: "sun.max.fill", share: share(Array(10..<17)), phrase: "between 10 am and 5 pm"),
            Personality(name: "Evening unwinder", symbol: "sunset.fill", share: share(Array(17..<21)), phrase: "between 5 and 9 pm"),
            Personality(name: "Night owl", symbol: "moon.stars.fill", share: share(Array(21..<24) + Array(0..<5)), phrase: "after 9 pm"),
        ]
        // Hour spans differ in length, so compare against an even spread.
        let lengths = [5.0, 7.0, 4.0, 8.0]
        var best: Personality?
        var bestScore = -1.0
        for (option, length) in zip(options, lengths) {
            let score: Double = option.share / length
            if score > bestScore { bestScore = score; best = option }
        }
        return best
    }

    var body: some View {
        let personality = Self.personality(hours)
        HStack(spacing: 16) {
            Canvas { context, size in
                Self.drawClock(in: &context, size: size, hours: hours, color: Color.listenAccent)
            }
            .frame(width: 140, height: 140)
            .accessibilityLabel("Listening by hour of the day")

            if let personality {
                VStack(alignment: .leading, spacing: 6) {
                    Image(systemName: personality.symbol)
                        .font(.title2)
                        .foregroundStyle(Color.listenAccent)
                    Text(personality.name).font(.headline)
                    Text(Self.sentence(personality))
                        .font(.subheadline)
                        .foregroundStyle(.secondary)
                }
            }
        }
    }

    private static func sentence(_ p: Personality) -> String {
        let percent: Int = Int((p.share * 100).rounded())
        return "\(percent)% of your listening is \(p.phrase)."
    }

    /// Midnight at the top, running clockwise; each hour a wedge as long as its listening.
    private static func drawClock(in context: inout GraphicsContext, size: CGSize, hours: [StatsReport.Bucket], color: Color) {
        var maxMinutes: Double = 1
        for bucket in hours { maxMinutes = Swift.max(maxMinutes, Double(bucket.minutes)) }
        let center = CGPoint(x: size.width / 2, y: size.height / 2)
        let outer: CGFloat = Swift.min(size.width, size.height) / 2
        let inner: CGFloat = outer * 0.34
        let face = CGRect(x: center.x - outer, y: center.y - outer, width: outer * 2, height: outer * 2)
        context.stroke(Path(ellipseIn: face), with: .color(.white.opacity(0.08)), lineWidth: 1)
        let step: Double = 2 * Double.pi / 24
        for bucket in hours {
            let fraction: Double = Double(bucket.minutes) / maxMinutes
            let reach: CGFloat = inner + (outer - inner) * CGFloat(Swift.max(0.04, fraction))
            let a0: Double = Double(bucket.id) * step - Double.pi / 2 + 0.02
            let a1: Double = Double(bucket.id + 1) * step - Double.pi / 2 - 0.02
            var wedge = Path()
            wedge.addArc(center: center, radius: inner, startAngle: .radians(a0), endAngle: .radians(a1), clockwise: false)
            wedge.addArc(center: center, radius: reach, startAngle: .radians(a1), endAngle: .radians(a0), clockwise: true)
            wedge.closeSubpath()
            let opacity: Double = 0.25 + 0.75 * fraction
            context.fill(wedge, with: .color(color.opacity(opacity)))
        }
        let labels: [(String, Int)] = [("12a", 0), ("6a", 6), ("12p", 12), ("6p", 18)]
        for (label, hour) in labels {
            let angle: Double = Double(hour) * step - Double.pi / 2
            let r: CGFloat = inner * 0.62
            let point = CGPoint(x: center.x + CGFloat(cos(angle)) * r, y: center.y + CGFloat(sin(angle)) * r)
            let text = Text(label).font(.system(size: 8, weight: .medium)).foregroundColor(.secondary)
            context.draw(text, at: point)
        }
    }
}

// MARK: - Mood map

/// Each month plotted by the average tempo and energy of what you played, joined in order.
struct MoodMapCard: View {
    @EnvironmentObject private var library: MusicLibrary
    let events: [PlayEvent]

    struct Point: Identifiable {
        let id: Date
        let label: String
        let bpm: Double
        let energy: Double
        let order: Int
    }

    private var points: [Point] {
        let calendar = Calendar.current
        let now = Date()
        let formatter = DateFormatter()
        formatter.dateFormat = "MMM"
        var result: [Point] = []
        for offset in (0..<12).reversed() {
            guard let base = calendar.date(byAdding: .month, value: -offset, to: now),
                  let month = calendar.dateInterval(of: .month, for: base) else { continue }
            var weight = 0.0, bpm = 0.0, energy = 0.0
            for event in events where event.start >= month.start && event.start < month.end {
                guard let a = library.track(event.trackID)?.analysis else { continue }
                weight += event.seconds
                bpm += a.bpm * event.seconds
                energy += a.energy * event.seconds
            }
            // Need at least 20 minutes of analysed listening for a fair average.
            guard weight >= 1200 else { continue }
            result.append(Point(id: month.start, label: formatter.string(from: month.start),
                                bpm: bpm / weight, energy: energy / weight * 100, order: result.count))
        }
        return result
    }

    var body: some View {
        let points = self.points
        StatsCard(title: "Mood Map", trailing: "Last 12 months") {
            if points.count < 2 {
                Text("Once you've listened across a couple of months (and songs have their tempo worked out), each month shows up here by its average tempo and energy.")
                    .font(.subheadline)
                    .foregroundStyle(.secondary)
            } else {
                VStack(alignment: .leading, spacing: 10) {
                    Chart {
                        ForEach(points) { p in
                            LineMark(x: .value("Tempo", p.bpm), y: .value("Energy", p.energy))
                                .foregroundStyle(Color.listenAccent.opacity(0.35))
                                .interpolationMethod(.catmullRom)
                        }
                        ForEach(points) { p in
                            PointMark(x: .value("Tempo", p.bpm), y: .value("Energy", p.energy))
                                .foregroundStyle(Color.listenAccent.opacity(0.35 + 0.65 * Double(p.order + 1) / Double(points.count)))
                                .symbolSize(p.order == points.count - 1 ? 120 : 50)
                                .annotation(position: .top, spacing: 3) {
                                    Text(p.label).font(.system(size: 9)).foregroundStyle(.secondary)
                                }
                        }
                    }
                    .chartXAxisLabel("Tempo (BPM)")
                    .chartYAxisLabel("Energy")
                    .chartXScale(domain: .automatic(includesZero: false))
                    .chartYScale(domain: .automatic(includesZero: false))
                    .frame(height: 200)
                    Text(summary(points))
                        .font(.subheadline)
                        .foregroundStyle(.secondary)
                }
            }
        }
    }

    private func summary(_ points: [Point]) -> String {
        guard let first = points.first, let last = points.last else { return "" }
        let energy = last.energy - first.energy
        let tempo = last.bpm - first.bpm
        let mood = abs(energy) < 4 ? "about as energetic as" : energy > 0 ? "more energetic than" : "calmer than"
        let pace = abs(tempo) < 3 ? "at a similar pace" : tempo > 0 ? "a bit faster" : "a bit slower"
        return "Lately your music is \(mood) in \(first.label), and \(pace). The biggest dot is this month."
    }
}

// MARK: - Monthly recap notification

/// Opens the recap when its notification is tapped.
final class NotificationRouter: NSObject, ObservableObject, UNUserNotificationCenterDelegate {
    static let shared = NotificationRouter()
    /// Set when "Your month in music" is tapped; Listen opens Stats, then Stats opens last month's recap.
    @Published var openMonthlyRecap = false

    func userNotificationCenter(_ center: UNUserNotificationCenter, didReceive response: UNNotificationResponse,
                                withCompletionHandler completionHandler: @escaping () -> Void) {
        if response.notification.request.content.userInfo["open"] as? String == "monthlyRecap" {
            DispatchQueue.main.async { self.openMonthlyRecap = true }
        }
        completionHandler()
    }

    func userNotificationCenter(_ center: UNUserNotificationCenter, willPresent notification: UNNotification,
                                withCompletionHandler completionHandler: @escaping (UNNotificationPresentationOptions) -> Void) {
        completionHandler([.banner, .sound])
    }
}

extension RecapReminder {
    static var isOn: Bool { UserDefaults.standard.bool(forKey: "monthlyReminder") }

    /// Schedules "Your December in music" for 10 am on the 1st, with this month's numbers so far.
    /// Called whenever Vela goes to the background, so the numbers stay current.
    static func refresh(history: ListeningHistory, library: MusicLibrary) {
        guard isOn else { return }
        let calendar = Calendar.current
        let now = Date()
        guard let month = calendar.dateInterval(of: .month, for: now) else { return }
        let events = history.events.filter { $0.start >= month.start && $0.start < month.end }
        let monthName = month.start.formatted(.dateTime.month(.wide))

        let center = UNUserNotificationCenter.current()
        center.removePendingNotificationRequests(withIdentifiers: [identifier, identifier + ".1", identifier + ".2"])

        // Next 1st: this month's recap, with numbers. The two after: a plain reminder, in case Vela isn't opened.
        for step in 0..<3 {
            guard let first = calendar.date(byAdding: .month, value: step + 1, to: month.start),
                  let fire = calendar.date(bySettingHour: 10, minute: 0, second: 0, of: first) else { continue }
            let content = UNMutableNotificationContent()
            content.sound = .default
            content.userInfo = ["open": "monthlyRecap"]
            if step == 0 && !events.isEmpty {
                let seconds = events.reduce(0) { $0 + $1.seconds }
                let plays = events.filter(\.countsAsPlay).count
                let topArtist = Dictionary(grouping: events) { StatsReport.info(for: $0, library: library).artist }
                    .max { $0.value.reduce(0) { $0 + $1.seconds } < $1.value.reduce(0) { $0 + $1.seconds } }?.key
                content.title = "Your \(monthName) in music"
                content.body = "\(StatsFormat.duration(seconds)) listened, \(plays) plays"
                    + (topArtist.map { ", and you couldn't stop playing \($0)" } ?? "")
                    + ". Tap for your recap."
            } else {
                content.title = "Your monthly recap is ready"
                content.body = "Last month's top songs, artists and listening time. Tap to play it."
            }
            let parts = calendar.dateComponents([.year, .month, .day, .hour, .minute], from: fire)
            let id = step == 0 ? identifier : identifier + ".\(step)"
            center.add(UNNotificationRequest(identifier: id, content: content,
                                             trigger: UNCalendarNotificationTrigger(dateMatching: parts, repeats: false)))
        }
    }
}
