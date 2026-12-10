import SwiftUI

// Habits: small daily check-ins ("water", "walk", "read"). Each habit keeps its own streak, and
// Wisp feeds on them too: it grows a little with your best habit streak and glows brighter on
// days you tick everything off. Kept in habits.json.

struct Habit: Codable, Identifiable, Hashable {
    var id = UUID()
    var name: String
    var emoji: String
    var created = Date()
    /// Days done, as "yyyy-MM-dd" in the phone's time zone.
    var done: Set<String> = []
}

final class HabitStore: ObservableObject {
    static let shared = HabitStore()

    @Published private(set) var habits: [Habit] = []
    /// Bumped on every change (Wisp's cached stats watch it).
    private(set) var version = 0

    static let emojis = ["\u{1F4A7}", "\u{1F6B6}", "\u{1F4DA}", "\u{1F9D8}", "\u{1F3CB}\u{FE0F}", "\u{1F34E}", "\u{1F634}",
                         "\u{270D}\u{FE0F}", "\u{1F3B8}", "\u{1F9F9}", "\u{1F48A}", "\u{1F4F5}", "\u{2600}\u{FE0F}", "\u{1F331}",
                         "\u{1F3A8}", "\u{1F4AA}", "\u{1F964}", "\u{1F9E0}", "\u{2764}\u{FE0F}", "\u{2B50}"]

    private let file: URL = {
        let support = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
            .appendingPathComponent("Vela", isDirectory: true)
        try? FileManager.default.createDirectory(at: support, withIntermediateDirectories: true)
        return support.appendingPathComponent("habits.json")
    }()

    private static let dayFormat: DateFormatter = {
        let f = DateFormatter()
        f.calendar = Calendar(identifier: .gregorian)
        f.locale = Locale(identifier: "en_US_POSIX")
        f.dateFormat = "yyyy-MM-dd"
        return f
    }()

    static func key(_ date: Date) -> String { dayFormat.string(from: date) }

    init() {
        if let data = try? Data(contentsOf: file), let saved = try? JSONDecoder().decode([Habit].self, from: data) {
            habits = saved
        }
    }

    // MARK: Changes

    func add(name: String, emoji: String) {
        let clean = name.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !clean.isEmpty else { return }
        habits.append(Habit(name: clean, emoji: emoji))
        changed()
    }

    func update(_ habit: Habit) {
        guard let i = habits.firstIndex(where: { $0.id == habit.id }) else { return }
        habits[i] = habit
        changed()
    }

    func delete(at offsets: IndexSet) {
        habits.remove(atOffsets: offsets)
        changed()
    }

    func move(from source: IndexSet, to destination: Int) {
        habits.move(fromOffsets: source, toOffset: destination)
        changed()
    }

    /// Ticks (or unticks) a habit for a day.
    func toggle(_ id: UUID, on date: Date = Date()) {
        guard let i = habits.firstIndex(where: { $0.id == id }) else { return }
        let day = Self.key(date)
        if habits[i].done.contains(day) { habits[i].done.remove(day) } else { habits[i].done.insert(day) }
        changed()
    }

    /// Ticks a habit for today (leaves it ticked if it already was).
    func markDone(_ id: UUID) {
        guard let i = habits.firstIndex(where: { $0.id == id }) else { return }
        let day = Self.key(Date())
        guard !habits[i].done.contains(day) else { return }
        habits[i].done.insert(day)
        changed()
    }

    private func changed() {
        version += 1
        if let data = try? JSONEncoder().encode(habits) { try? data.write(to: file, options: .atomic) }
    }

    // MARK: Streaks

    func isDone(_ habit: Habit, on date: Date = Date()) -> Bool {
        habit.done.contains(Self.key(date))
    }

    /// Days in a row up to today (or up to yesterday, if today isn't ticked yet).
    func streak(_ habit: Habit, now: Date = Date()) -> Int {
        let calendar = Calendar.current
        var day = calendar.startOfDay(for: now)
        if !habit.done.contains(Self.key(day)) {
            guard let yesterday = calendar.date(byAdding: .day, value: -1, to: day) else { return 0 }
            day = yesterday
        }
        var count = 0
        while habit.done.contains(Self.key(day)) {
            count += 1
            guard let previous = calendar.date(byAdding: .day, value: -1, to: day) else { break }
            day = previous
        }
        return count
    }

    var bestStreak: Int { habits.map { streak($0) }.max() ?? 0 }

    var allDoneToday: Bool { !habits.isEmpty && habits.allSatisfy { isDone($0) } }

    /// Wisp's extra size from habits: up to 8% bigger with a long habit streak, plus a little more
    /// on days everything is ticked off.
    var wispGrowth: Double {
        guard !habits.isEmpty else { return 0 }
        return min(0.08, Double(bestStreak) * 0.006) + (allDoneToday ? 0.03 : 0)
    }
}

// MARK: - Launcher row

/// Today's habits as chips on the launcher: tap one to tick it off.
struct LauncherHabitsRow: View {
    @ObservedObject private var store = HabitStore.shared
    @State private var showHabits = false
    @State private var showBreathing = false
    @State private var cheer: UUID?

    var body: some View {
        ScrollView(.horizontal, showsIndicators: false) {
            HStack(spacing: 8) {
                ForEach(store.habits) { habit in
                    let done = store.isDone(habit)
                    Button {
                        Haptics.tap()
                        withAnimation(.spring(response: 0.3, dampingFraction: 0.6)) {
                            store.toggle(habit.id)
                            cheer = store.isDone(habit) ? habit.id : nil
                        }
                    } label: {
                        HStack(spacing: 6) {
                            Text(habit.emoji)
                            Text(habit.name).lineLimit(1)
                            if done {
                                Image(systemName: "checkmark").font(.caption2.weight(.bold))
                            }
                        }
                        .font(.footnote.weight(.semibold))
                        .padding(.horizontal, 12)
                        .padding(.vertical, 8)
                        .foregroundStyle(done ? Color.black : Color.white)
                        .background(Capsule().fill(done ? Color.green.opacity(0.85) : Color.white.opacity(0.1)))
                        .scaleEffect(cheer == habit.id ? 1.08 : 1)
                    }
                    .buttonStyle(.plain)
                    .accessibilityLabel("\(habit.name), \(done ? "done today" : "not done yet")")
                }
                Button {
                    Haptics.tap()
                    showBreathing = true
                } label: {
                    Label("Breathe", systemImage: "wind")
                        .font(.footnote.weight(.semibold))
                        .padding(.horizontal, 12)
                        .padding(.vertical, 8)
                        .foregroundStyle(.white)
                        .background(Capsule().fill(Color.listenAccent.opacity(0.35)))
                }
                .buttonStyle(.plain)
                Button {
                    Haptics.tap()
                    showHabits = true
                } label: {
                    Label(store.habits.isEmpty ? "Add a daily habit" : "Habits", systemImage: store.habits.isEmpty ? "plus" : "checklist")
                        .font(.footnote.weight(.semibold))
                        .padding(.horizontal, 12)
                        .padding(.vertical, 8)
                        .foregroundStyle(.secondary)
                        .background(Capsule().stroke(Color.white.opacity(0.15), lineWidth: 1))
                }
                .buttonStyle(.plain)
            }
            .padding(.horizontal, 24)
        }
        .padding(.horizontal, -24)
        .onChange(of: cheer) { id in
            guard id != nil else { return }
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.35) {
                withAnimation(.spring(response: 0.3, dampingFraction: 0.7)) { cheer = nil }
            }
        }
        .sheet(isPresented: $showHabits) { HabitsView() }
        .fullScreenCover(isPresented: $showBreathing) { BreathingView() }
    }
}

// MARK: - Habits screen

struct HabitsView: View {
    @Environment(\.dismiss) private var dismiss
    @ObservedObject private var store = HabitStore.shared
    @AppStorage("orbName") private var wispName = "Wisp"
    @State private var adding = false
    @State private var editing: Habit?
    @State private var breathing = false

    var body: some View {
        NavigationStack {
            List {
                Section {
                    if store.habits.isEmpty {
                        Text("No habits yet. Add one, then tick it off each day on the launcher.")
                            .foregroundStyle(.secondary)
                    }
                    ForEach(store.habits) { habit in
                        HabitRow(habit: habit)
                            .contentShape(Rectangle())
                            .contextMenu {
                                Button { editing = habit } label: { Label("Edit", systemImage: "pencil") }
                            }
                    }
                    .onDelete { store.delete(at: $0) }
                    .onMove { store.move(from: $0, to: $1) }
                    Button {
                        adding = true
                    } label: {
                        Label("Add Habit", systemImage: "plus.circle.fill")
                    }
                    Button {
                        breathing = true
                    } label: {
                        Label("Breathe with \(wispName)", systemImage: "wind")
                    }
                } footer: {
                    Text("Tap a day to tick it or untick it. \(wispName) grows a little with your best habit streak and glows brighter on days you do them all. Swipe to delete; hold to rename.")
                }
            }
            .navigationTitle("Habits")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) { EditButton() }
                ToolbarItem(placement: .confirmationAction) { Button("Done") { dismiss() } }
            }
            .sheet(isPresented: $adding) { HabitEditor(habit: nil) }
            .fullScreenCover(isPresented: $breathing) { BreathingView() }
            .sheet(item: $editing) { habit in HabitEditor(habit: habit) }
        }
        .tint(.listenAccent)
    }
}

private struct HabitRow: View {
    @ObservedObject private var store = HabitStore.shared
    let habit: Habit

    var body: some View {
        let streak = store.streak(habit)
        let calendar = Calendar.current
        let today = calendar.startOfDay(for: Date())
        let days: [Date] = (0..<7).reversed().compactMap { calendar.date(byAdding: .day, value: -$0, to: today) }
        VStack(alignment: .leading, spacing: 8) {
            HStack {
                Text(habit.emoji).font(.title2)
                VStack(alignment: .leading, spacing: 1) {
                    Text(habit.name).font(.body.weight(.semibold))
                    Text(streak == 0 ? "No streak yet" : "\(streak)-day streak")
                        .font(.caption)
                        .foregroundStyle(streak == 0 ? Color.secondary : Color.green)
                }
                Spacer()
            }
            HStack(spacing: 6) {
                ForEach(days, id: \.self) { day in
                    let done = habit.done.contains(HabitStore.key(day))
                    Button {
                        Haptics.tap()
                        store.toggle(habit.id, on: day)
                    } label: {
                        VStack(spacing: 3) {
                            Text(day.formatted(.dateTime.weekday(.narrow)))
                                .font(.caption2)
                                .foregroundStyle(.secondary)
                            Circle()
                                .fill(done ? Color.green : Color.white.opacity(0.08))
                                .overlay(Circle().stroke(calendar.isDateInToday(day) ? Color.white.opacity(0.6) : .clear, lineWidth: 1.5))
                                .overlay {
                                    if done { Image(systemName: "checkmark").font(.caption2.weight(.bold)).foregroundStyle(.black) }
                                }
                                .frame(width: 30, height: 30)
                        }
                        .frame(maxWidth: .infinity)
                    }
                    .buttonStyle(.plain)
                }
            }
        }
        .padding(.vertical, 4)
    }
}

private struct HabitEditor: View {
    @Environment(\.dismiss) private var dismiss
    let habit: Habit?
    @State private var name = ""
    @State private var emoji = HabitStore.emojis[0]

    private let columns = [GridItem(.adaptive(minimum: 44), spacing: 8)]

    var body: some View {
        NavigationStack {
            Form {
                Section {
                    TextField("e.g. Drink water", text: $name)
                }
                Section("Emoji") {
                    LazyVGrid(columns: columns, spacing: 8) {
                        ForEach(HabitStore.emojis, id: \.self) { item in
                            Button {
                                emoji = item
                            } label: {
                                Text(item)
                                    .font(.title2)
                                    .frame(width: 44, height: 44)
                                    .background(RoundedRectangle(cornerRadius: 10).fill(emoji == item ? Color.listenAccent.opacity(0.35) : .clear))
                            }
                            .buttonStyle(.plain)
                        }
                    }
                    .padding(.vertical, 4)
                }
            }
            .navigationTitle(habit == nil ? "New Habit" : "Edit Habit")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) { Button("Cancel") { dismiss() } }
                ToolbarItem(placement: .confirmationAction) {
                    Button(habit == nil ? "Add" : "Save") {
                        if var habit {
                            let clean = name.trimmingCharacters(in: .whitespacesAndNewlines)
                            if !clean.isEmpty { habit.name = clean }
                            habit.emoji = emoji
                            HabitStore.shared.update(habit)
                        } else {
                            HabitStore.shared.add(name: name, emoji: emoji)
                        }
                        dismiss()
                    }
                    .fontWeight(.semibold)
                    .disabled(name.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
                }
            }
            .onAppear {
                if let habit {
                    name = habit.name
                    emoji = habit.emoji
                }
            }
        }
        .tint(.listenAccent)
    }
}
