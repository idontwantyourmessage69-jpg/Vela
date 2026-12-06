import SwiftUI

// Tag filter chips for Songs, the weekly mood ring for Stats, and song stories for Song Info.

/// A row of tag chips: "All" plus each tag. Tap one to show only those songs.
struct TagFilterBar: View {
    let tags: [String]
    @Binding var selected: String?

    var body: some View {
        ScrollView(.horizontal, showsIndicators: false) {
            HStack(spacing: 8) {
                Button {
                    selected = nil
                } label: {
                    Text("All")
                        .font(.caption.weight(.semibold))
                        .padding(.horizontal, 12)
                        .padding(.vertical, 5)
                        .foregroundStyle(selected == nil ? Color.black : Color.white)
                        .background(Capsule().fill(selected == nil ? Color.white : Color.white.opacity(0.12)))
                }
                ForEach(tags, id: \.self) { tag in
                    Button {
                        Haptics.tap()
                        selected = selected == tag ? nil : tag
                    } label: {
                        TagChip(tag: tag, selected: selected == tag)
                    }
                }
            }
            .buttonStyle(.plain)
            .padding(.horizontal, 16)
        }
        .listRowInsets(EdgeInsets(top: 4, leading: 0, bottom: 4, trailing: 0))
        .listRowSeparator(.hidden)
    }
}

// MARK: - Mood ring

/// Stats: one ring per day for the last week, coloured by the tag mood you played most.
struct MoodRingCard: View {
    @EnvironmentObject private var library: MusicLibrary
    let events: [PlayEvent]

    struct Day: Identifiable {
        let id: Date
        let letter: String
        let mood: OrbWeather
        let minutes: Double
        let isToday: Bool
    }

    private var days: [Day] {
        let calendar = Calendar.current
        let today = calendar.startOfDay(for: Date())
        let formatter = DateFormatter()
        formatter.dateFormat = "EEEEE"
        var result: [Day] = []
        for offset in (0..<7).reversed() {
            guard let start = calendar.date(byAdding: .day, value: -offset, to: today),
                  let end = calendar.date(byAdding: .day, value: 1, to: start) else { continue }
            var weights: [OrbWeather: Double] = [:]
            var total = 0.0
            for event in events where event.start >= start && event.start < end {
                total += event.seconds
                let tags = library.track(event.trackID)?.tagList ?? []
                let mood = OrbWeather.from(tags: tags)
                if mood != .none { weights[mood, default: 0] += event.seconds }
            }
            let top = weights.max { $0.value < $1.value }?.key ?? .none
            result.append(Day(id: start, letter: formatter.string(from: start), mood: top,
                              minutes: total / 60, isToday: offset == 0))
        }
        return result
    }

    var body: some View {
        let days = self.days
        let tagged = days.filter { $0.mood != .none }.count
        StatsCard(title: "Mood Ring", trailing: "This week") {
            HStack(spacing: 0) {
                ForEach(days) { day in
                    VStack(spacing: 6) {
                        ring(day)
                        Text(day.letter)
                            .font(.caption2.weight(day.isToday ? .bold : .regular))
                            .foregroundStyle(day.isToday ? Color.primary : Color.secondary)
                    }
                    .frame(maxWidth: .infinity)
                }
            }
            Text(tagged == 0
                 ? "Tag your songs (gym, rainy, chill…) and each day here takes the colour of the mood you played most."
                 : "Each day shows the tag mood you played most. Grey days had no tagged songs.")
                .font(.caption)
                .foregroundStyle(.secondary)
        }
    }

    private func ring(_ day: Day) -> some View {
        let hue: Double? = day.mood.hue
        let color: Color = hue.map { Color(hue: $0, saturation: 0.75, brightness: 1) } ?? Color.white.opacity(day.minutes > 0 ? 0.35 : 0.12)
        let fill: Double = min(1, day.minutes / 60)
        return ZStack {
            Circle().stroke(color.opacity(0.25), lineWidth: 5)
            Circle()
                .trim(from: 0, to: max(0.02, fill))
                .stroke(color, style: StrokeStyle(lineWidth: 5, lineCap: .round))
                .rotationEffect(.degrees(-90))
            if day.mood != .none {
                Text(day.mood.emoji).font(.system(size: 14))
            }
        }
        .frame(width: 36, height: 36)
        .accessibilityLabel("\(day.letter): \(day.mood == .none ? "no mood" : day.mood.title), \(Int(day.minutes)) minutes")
    }
}

// MARK: - Song story

/// Song Info: when you met this song, and a year of plays month by month.
struct SongStorySection: View {
    let events: [PlayEvent]

    private struct Month: Identifiable {
        let id: Date
        let label: String
        let plays: Int
    }

    private var months: [Month] {
        let calendar = Calendar.current
        let formatter = DateFormatter()
        formatter.dateFormat = "MMMMM"
        var result: [Month] = []
        for offset in (0..<12).reversed() {
            guard let base = calendar.date(byAdding: .month, value: -offset, to: Date()),
                  let month = calendar.dateInterval(of: .month, for: base) else { continue }
            let plays = events.filter { $0.countsAsPlay && $0.start >= month.start && $0.start < month.end }.count
            result.append(Month(id: month.start, label: formatter.string(from: month.start), plays: plays))
        }
        return result
    }

    var body: some View {
        let first = events.map(\.start).min()
        let plays = events.filter(\.countsAsPlay)
        let months = self.months
        let peak = months.max { $0.plays < $1.plays }
        let biggest: Int = max(1, peak?.plays ?? 1)
        Section {
            if let first {
                VStack(alignment: .leading, spacing: 4) {
                    Text("You met on \(first.formatted(date: .long, time: .omitted))")
                        .font(.subheadline.weight(.semibold))
                    Text(storyLine(first: first, plays: plays.count, peak: peak))
                        .font(.footnote)
                        .foregroundStyle(.secondary)
                }
                .padding(.vertical, 2)

                VStack(spacing: 6) {
                    HStack(alignment: .bottom, spacing: 4) {
                        ForEach(months) { month in
                            let height: Double = 6 + 64 * Double(month.plays) / Double(biggest)
                            RoundedRectangle(cornerRadius: 3, style: .continuous)
                                .fill(month.plays > 0 ? Color.listenAccent : Color.white.opacity(0.1))
                                .frame(height: CGFloat(height))
                                .frame(maxWidth: .infinity)
                        }
                    }
                    .frame(height: 70, alignment: .bottom)
                    HStack(spacing: 4) {
                        ForEach(months) { month in
                            Text(month.label)
                                .font(.system(size: 9))
                                .foregroundStyle(.secondary)
                                .frame(maxWidth: .infinity)
                        }
                    }
                }
                .padding(.vertical, 4)
                .accessibilityElement(children: .ignore)
                .accessibilityLabel("Plays per month over the last year")
            } else {
                Text("Your story with this song starts the first time you play it.")
                    .foregroundStyle(.secondary)
            }
        } header: {
            Text("Your year with this song")
        }
    }

    private func storyLine(first: Date, plays: Int, peak: Month?) -> String {
        let days = Calendar.current.dateComponents([.day], from: first, to: Date()).day ?? 0
        var line = days < 1 ? "That was today. " : "That was \(days) day\(days == 1 ? "" : "s") ago. "
        line += "Played \(plays) time\(plays == 1 ? "" : "s") since"
        if let peak, peak.plays > 1 {
            let formatter = DateFormatter()
            formatter.dateFormat = "MMMM"
            line += ", most of all in \(formatter.string(from: peak.id))"
        }
        return line + "."
    }
}
