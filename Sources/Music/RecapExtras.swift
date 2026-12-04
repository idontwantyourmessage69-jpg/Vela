import SwiftUI
import UserNotifications

// MARK: - Which recap to open

struct RecapRequest: Identifiable {
    let id = UUID()
    let range: StatsRange
    let previousRange: StatsRange?
    let period: StatsPeriod
    let source: StatsSource
}

/// "Your 2026 Recap is ready" (December and the first week of January) and
/// "Your November Recap" (first week of each month).
struct RecapBanners: View {
    let open: (RecapRequest) -> Void

    var body: some View {
        let calendar = Calendar.current
        let now = Date()
        let month = calendar.component(.month, from: now)
        let day = calendar.component(.day, from: now)
        let year = calendar.component(.year, from: now)

        VStack(spacing: 10) {
            if month == 12 || (month == 1 && day <= 7) {
                let offset = month == 12 ? 0 : -1
                banner(title: "Your \(year + offset) Recap is ready", subtitle: "Your year in music, story-style", symbol: "sparkles") {
                    open(RecapRequest(range: StatsCalendar.range(.year, offset: offset),
                                      previousRange: StatsCalendar.range(.year, offset: offset - 1),
                                      period: .year, source: .all))
                }
            }
            if day <= 7 {
                let last = StatsCalendar.range(.month, offset: -1)
                banner(title: "Your \(Self.monthName(last.start)) Recap", subtitle: "Last month's top songs and more", symbol: "calendar") {
                    open(RecapRequest(range: last, previousRange: StatsCalendar.range(.month, offset: -2),
                                      period: .month, source: .all))
                }
            }
        }
    }

    private static func monthName(_ date: Date) -> String {
        let f = DateFormatter()
        f.dateFormat = "MMMM"
        return f.string(from: date)
    }

    private func banner(title: String, subtitle: String, symbol: String, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            HStack(spacing: 12) {
                Image(systemName: symbol)
                    .font(.title3.weight(.bold))
                    .frame(width: 40, height: 40)
                    .background(.white.opacity(0.18), in: Circle())
                VStack(alignment: .leading, spacing: 2) {
                    Text(title).font(.headline)
                    Text(subtitle).font(.caption).opacity(0.85)
                }
                Spacer()
                Image(systemName: "play.fill")
            }
            .foregroundStyle(.white)
            .padding(14)
            .background(
                LinearGradient(colors: [.watchAccent, .listenAccent], startPoint: .leading, endPoint: .trailing),
                in: RoundedRectangle(cornerRadius: 16, style: .continuous)
            )
        }
        .buttonStyle(.plain)
    }
}

// MARK: - Monthly reminder

enum RecapReminder {
    static let identifier = "vela.monthlyRecap"

    /// Asks for permission if needed, then schedules a reminder on the 1st of every month at 10am.
    static func enable() async -> Bool {
        let center = UNUserNotificationCenter.current()
        let granted = (try? await center.requestAuthorization(options: [.alert, .sound])) ?? false
        guard granted else { return false }
        let content = UNMutableNotificationContent()
        content.title = "Your monthly recap is ready"
        content.body = "Open Vela to see last month's top songs, artists and listening time."
        content.sound = .default
        var when = DateComponents()
        when.day = 1
        when.hour = 10
        let request = UNNotificationRequest(identifier: identifier, content: content,
                                            trigger: UNCalendarNotificationTrigger(dateMatching: when, repeats: true))
        try? await center.add(request)
        return true
    }

    static func disable() {
        UNUserNotificationCenter.current().removePendingNotificationRequests(withIdentifiers: [identifier])
    }
}

// MARK: - Weekly goal

struct GoalCard: View {
    @EnvironmentObject private var history: ListeningHistory
    @AppStorage("weeklyGoalMinutes") private var goalMinutes = 0

    private let choices = [60, 120, 180, 300, 420, 600, 900]

    var body: some View {
        let week = StatsCalendar.range(.week, offset: 0)
        let seconds = history.events.filter { $0.start >= week.start && $0.start < week.end }.reduce(0) { $0 + $1.seconds }
        let fraction = goalMinutes > 0 ? min(1, seconds / Double(goalMinutes * 60)) : 0

        StatsCard {
            HStack(spacing: 16) {
                ZStack {
                    Circle().stroke(Color.white.opacity(0.1), lineWidth: 8)
                    Circle()
                        .trim(from: 0, to: fraction)
                        .stroke(
                            AngularGradient(colors: [.watchAccent, .listenAccent, .watchAccent], center: .center),
                            style: StrokeStyle(lineWidth: 8, lineCap: .round)
                        )
                        .rotationEffect(.degrees(-90))
                    Image(systemName: fraction >= 1 ? "checkmark" : "target")
                        .font(.headline)
                        .foregroundStyle(fraction >= 1 ? Color.listenAccent : Color.secondary)
                }
                .frame(width: 58, height: 58)

                VStack(alignment: .leading, spacing: 3) {
                    Text("Weekly Goal").font(.headline)
                    if goalMinutes > 0 {
                        Text("\(StatsFormat.duration(seconds)) of \(StatsFormat.minutes(Double(goalMinutes))) this week")
                            .font(.subheadline)
                            .foregroundStyle(.secondary)
                        if fraction >= 1 {
                            Text("Goal reached \u{2014} nice!")
                                .font(.caption.weight(.semibold))
                                .foregroundStyle(Color.listenAccent)
                        }
                    } else {
                        Text("Set a weekly listening target")
                            .font(.subheadline)
                            .foregroundStyle(.secondary)
                    }
                }
                Spacer()
                Menu {
                    Picker("Weekly goal", selection: $goalMinutes) {
                        Text("Off").tag(0)
                        ForEach(choices, id: \.self) { Text(StatsFormat.minutes(Double($0))).tag($0) }
                    }
                } label: {
                    Image(systemName: "slider.horizontal.3")
                        .frame(width: 36, height: 36)
                }
            }
        }
    }
}

// MARK: - Achievements

struct Achievement: Identifiable {
    let id: String
    let title: String
    let detail: String
    let symbol: String
    let value: Double
    let target: Double

    var progress: Double { min(1, value / target) }
    var unlocked: Bool { value >= target }
}

enum Achievements {
    static func all(history: ListeningHistory, library: MusicLibrary) -> [Achievement] {
        let calendar = Calendar.current
        let plays = history.events.filter(\.countsAsPlay)
        let hours = history.events.reduce(0) { $0 + $1.seconds } / 3600
        let streak = StatsReport.streaks(history.events).longest
        let artists = Set(plays.map { StatsReport.info(for: $0, library: library).artist.lowercased() }).count
        let topSongPlays = Dictionary(grouping: plays, by: \.trackID).values.map(\.count).max() ?? 0
        let night = plays.filter { (0..<5).contains(calendar.component(.hour, from: $0.start)) }.count
        let morning = plays.filter { (5..<8).contains(calendar.component(.hour, from: $0.start)) }.count
        let liked = library.tracks.filter(\.isLiked).count

        func make(_ id: String, _ title: String, _ detail: String, _ symbol: String, _ value: Double, _ target: Double) -> Achievement {
            Achievement(id: id, title: title, detail: detail, symbol: symbol, value: value, target: target)
        }
        return [
            make("first", "First Note", "Play your first song", "music.note", Double(plays.count), 1),
            make("h10", "Warming Up", "Listen for 10 hours", "headphones", hours, 10),
            make("h100", "Devoted", "Listen for 100 hours", "headphones.circle.fill", hours, 100),
            make("h500", "Lifer", "Listen for 500 hours", "infinity", hours, 500),
            make("p100", "Hundred Club", "Play 100 songs", "play.circle", Double(plays.count), 100),
            make("p1000", "Thousand Club", "Play 1,000 songs", "play.circle.fill", Double(plays.count), 1000),
            make("s7", "On a Roll", "Listen 7 days in a row", "flame", Double(streak), 7),
            make("s30", "Unstoppable", "Listen 30 days in a row", "flame.fill", Double(streak), 30),
            make("a25", "Explorer", "Play 25 different artists", "map", Double(artists), 25),
            make("a100", "Globetrotter", "Play 100 different artists", "globe", Double(artists), 100),
            make("loyal", "Loyal Fan", "Play one song 25 times", "repeat.1", Double(topSongPlays), 25),
            make("owl", "Night Owl", "25 plays between midnight and 5am", "moon.stars.fill", Double(night), 25),
            make("bird", "Early Bird", "25 plays between 5 and 8am", "sunrise.fill", Double(morning), 25),
            make("lib100", "Collector", "Have 100 songs in your library", "square.stack.3d.up", Double(library.tracks.count), 100),
            make("lib500", "Archivist", "Have 500 songs in your library", "building.columns", Double(library.tracks.count), 500),
            make("pl5", "Curator", "Make 5 playlists", "music.note.list", Double(library.playlists.count), 5),
            make("like50", "Big Heart", "Like 50 songs", "heart.fill", Double(liked), 50),
        ]
    }
}

struct AchievementsCard: View {
    @EnvironmentObject private var history: ListeningHistory
    @EnvironmentObject private var library: MusicLibrary
    @State private var showAll = false

    var body: some View {
        let list = Achievements.all(history: history, library: library)
        let unlocked = list.filter(\.unlocked)
        let next = list.filter { !$0.unlocked }.sorted { $0.progress > $1.progress }.first

        Button { showAll = true } label: {
            StatsCard(title: "Achievements", trailing: "\(unlocked.count) of \(list.count)") {
                VStack(alignment: .leading, spacing: 12) {
                    HStack(spacing: 10) {
                        ForEach(unlocked.suffix(6)) { badge in
                            BadgeIcon(achievement: badge, size: 38)
                        }
                        if unlocked.isEmpty {
                            Text("Your first badge is one song away.")
                                .font(.subheadline)
                                .foregroundStyle(.secondary)
                        }
                    }
                    if let next {
                        VStack(alignment: .leading, spacing: 4) {
                            Text("Next: \(next.title) \u{2014} \(next.detail)")
                                .font(.caption)
                                .foregroundStyle(.secondary)
                            ProgressView(value: next.progress)
                                .tint(.listenAccent)
                        }
                    }
                }
            }
        }
        .buttonStyle(.plain)
        .sheet(isPresented: $showAll) {
            AchievementsSheet(list: list)
        }
    }
}

struct BadgeIcon: View {
    let achievement: Achievement
    var size: CGFloat = 52

    var body: some View {
        Image(systemName: achievement.symbol)
            .font(.system(size: size * 0.42, weight: .bold))
            .foregroundStyle(achievement.unlocked ? Color.white : Color.white.opacity(0.3))
            .frame(width: size, height: size)
            .background(
                achievement.unlocked
                    ? LinearGradient(colors: [.watchAccent, .listenAccent], startPoint: .topLeading, endPoint: .bottomTrailing)
                    : LinearGradient(colors: [Color(white: 0.16), Color(white: 0.12)], startPoint: .top, endPoint: .bottom),
                in: Circle()
            )
    }
}

struct AchievementsSheet: View {
    @Environment(\.dismiss) private var dismiss
    let list: [Achievement]

    var body: some View {
        NavigationStack {
            ScrollView {
                LazyVGrid(columns: [GridItem(.flexible(), spacing: 14), GridItem(.flexible(), spacing: 14)], spacing: 14) {
                    ForEach(list) { badge in
                        VStack(spacing: 8) {
                            BadgeIcon(achievement: badge, size: 60)
                            Text(badge.title).font(.subheadline.weight(.bold))
                            Text(badge.detail)
                                .font(.caption)
                                .foregroundStyle(.secondary)
                                .multilineTextAlignment(.center)
                                .lineLimit(2)
                            if badge.unlocked {
                                Label("Unlocked", systemImage: "checkmark.seal.fill")
                                    .font(.caption2.weight(.semibold))
                                    .foregroundStyle(Color.listenAccent)
                            } else {
                                ProgressView(value: badge.progress)
                                    .tint(.listenAccent)
                                Text("\(Int(badge.value.rounded(.down))) / \(Int(badge.target))")
                                    .font(.caption2.monospacedDigit())
                                    .foregroundStyle(.secondary)
                            }
                        }
                        .padding(14)
                        .frame(maxWidth: .infinity)
                        .background(Color(white: 0.09), in: RoundedRectangle(cornerRadius: 16, style: .continuous))
                    }
                }
                .padding(16)
            }
            .navigationTitle("Achievements")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .confirmationAction) {
                    Button("Done") { dismiss() }
                }
            }
        }
        .tint(.listenAccent)
    }
}
