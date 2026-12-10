import SwiftUI

// Breathe with Wisp: a short guided breathing exercise. Wisp swells as you breathe in, holds,
// and shrinks as you breathe out, with soft haptics so it works with your eyes closed.
// Finishing can tick off a habit.

enum BreathPattern: String, CaseIterable, Identifiable {
    case calm, box, relax

    var id: String { rawValue }

    var name: String {
        switch self {
        case .calm: return "Calm"
        case .box: return "Box"
        case .relax: return "4-7-8"
        }
    }

    var detail: String {
        switch self {
        case .calm: return "In 4, out 6. Settles you down."
        case .box: return "In 4, hold 4, out 4, hold 4. Steady focus."
        case .relax: return "In 4, hold 7, out 8. Deep relaxation, good before sleep."
        }
    }

    var phases: [BreathPhase] {
        switch self {
        case .calm: return [.init(kind: .inhale, seconds: 4), .init(kind: .exhale, seconds: 6)]
        case .box: return [.init(kind: .inhale, seconds: 4), .init(kind: .holdIn, seconds: 4),
                           .init(kind: .exhale, seconds: 4), .init(kind: .holdOut, seconds: 4)]
        case .relax: return [.init(kind: .inhale, seconds: 4), .init(kind: .holdIn, seconds: 7), .init(kind: .exhale, seconds: 8)]
        }
    }

    var cycleSeconds: Double { phases.reduce(0) { $0 + $1.seconds } }
}

struct BreathPhase {
    enum Kind { case inhale, holdIn, exhale, holdOut }
    let kind: Kind
    let seconds: Double

    var label: String {
        switch kind {
        case .inhale: return "Breathe in"
        case .holdIn, .holdOut: return "Hold"
        case .exhale: return "Breathe out"
        }
    }

    /// Wisp's size at the end of this phase.
    var scale: CGFloat {
        switch kind {
        case .inhale, .holdIn: return 1.35
        case .exhale, .holdOut: return 0.75
        }
    }
}

struct BreathingView: View {
    @EnvironmentObject private var library: MusicLibrary
    @EnvironmentObject private var history: ListeningHistory
    @Environment(\.dismiss) private var dismiss
    @ObservedObject private var habits = HabitStore.shared
    @AppStorage("orbLook") private var lookRaw = OrbLook.spark.rawValue
    @AppStorage("orbName") private var wispName = "Wisp"
    @AppStorage("breathePattern") private var patternRaw = BreathPattern.calm.rawValue
    @AppStorage("breatheMinutes") private var minutes = 2
    /// The habit a finished session ticks off ("" = none).
    @AppStorage("breatheHabit") private var habitID = ""

    private enum Stage { case setup, running, done }
    @State private var stage = Stage.setup
    @State private var scale: CGFloat = 0.75
    @State private var phaseLabel = ""
    @State private var endDate = Date()
    @State private var breaths = 0
    @State private var pokedAt = Date.distantPast
    @State private var session: Task<Void, Never>?

    private var pattern: BreathPattern { BreathPattern(rawValue: patternRaw) ?? .calm }

    var body: some View {
        NavigationStack {
            ZStack {
                LinearGradient(colors: [Color(hue: 0.68, saturation: 0.5, brightness: 0.16), .black],
                               startPoint: .top, endPoint: .bottom)
                    .ignoresSafeArea()
                switch stage {
                case .setup: setup
                case .running: running
                case .done: done
                }
            }
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button(stage == .running ? "Stop" : "Close") { stop(); dismiss() }
                }
            }
            .navigationTitle(stage == .setup ? "Breathe with \(wispName)" : "")
            .navigationBarTitleDisplayMode(.inline)
        }
        .tint(.listenAccent)
        .onAppear {
            if habitID.isEmpty, let match = habits.habits.first(where: { $0.name.lowercased().contains("breath") }) {
                habitID = match.id.uuidString
            }
        }
        .onDisappear { stop() }
    }

    private var orb: some View {
        var stats = OrbStats.compute(history: history, library: library)
        stats.asleep = false
        return OrbView(stats: stats, look: OrbLook(rawValue: lookRaw) ?? .spark, pokedAt: pokedAt, tempo: 0.45)
    }

    // MARK: Setup

    private var setup: some View {
        ScrollView {
            VStack(spacing: 22) {
                orb
                    .frame(width: 170, height: 170)
                    .scaleEffect(0.9)
                    .padding(.top, 12)

                VStack(alignment: .leading, spacing: 10) {
                    Text("Pattern").font(.headline)
                    ForEach(BreathPattern.allCases) { option in
                        Button {
                            Haptics.tap()
                            patternRaw = option.rawValue
                        } label: {
                            HStack {
                                VStack(alignment: .leading, spacing: 2) {
                                    Text(option.name).font(.body.weight(.semibold))
                                    Text(option.detail).font(.caption).foregroundStyle(.secondary)
                                }
                                Spacer()
                                Image(systemName: option == pattern ? "checkmark.circle.fill" : "circle")
                                    .foregroundStyle(option == pattern ? Color.listenAccent : .secondary)
                            }
                            .padding(12)
                            .background(RoundedRectangle(cornerRadius: 14).fill(Color.white.opacity(option == pattern ? 0.1 : 0.05)))
                        }
                        .buttonStyle(.plain)
                    }
                }

                VStack(alignment: .leading, spacing: 10) {
                    Text("Length").font(.headline)
                    Picker("Length", selection: $minutes) {
                        Text("1 min").tag(1)
                        Text("2 min").tag(2)
                        Text("3 min").tag(3)
                    }
                    .pickerStyle(.segmented)
                }

                if !habits.habits.isEmpty {
                    HStack {
                        Text("Counts as habit").font(.headline)
                        Spacer()
                        Picker("Counts as habit", selection: $habitID) {
                            Text("None").tag("")
                            ForEach(habits.habits) { habit in
                                Text("\(habit.emoji) \(habit.name)").tag(habit.id.uuidString)
                            }
                        }
                    }
                } else {
                    Button {
                        HabitStore.shared.add(name: "Breathe", emoji: "\u{1F9D8}")
                        if let made = HabitStore.shared.habits.last { habitID = made.id.uuidString }
                    } label: {
                        Label("Add a \u{201C}Breathe\u{201D} habit this ticks off", systemImage: "plus.circle")
                    }
                }

                Button(action: start) {
                    Text("Begin")
                        .font(.headline)
                        .frame(maxWidth: .infinity)
                        .padding(.vertical, 6)
                }
                .buttonStyle(.borderedProminent)
                .padding(.top, 6)

                Text("Close your eyes if you like: a soft tap marks each change, and gentle ticks count you through.")
                    .font(.footnote)
                    .foregroundStyle(.secondary)
                    .multilineTextAlignment(.center)
            }
            .padding(24)
        }
    }

    // MARK: Running

    private var running: some View {
        VStack(spacing: 30) {
            Spacer()
            orb
                .frame(width: 200, height: 200)
                .scaleEffect(scale)
                .frame(width: 290, height: 290)
            Text(phaseLabel)
                .font(.system(size: 30, weight: .semibold, design: .rounded))
                .contentTransition(.opacity)
                .animation(.easeInOut(duration: 0.4), value: phaseLabel)
            TimelineView(.periodic(from: .now, by: 1)) { context in
                let left = max(0, Int(endDate.timeIntervalSince(context.date).rounded(.up)))
                Text(String(format: "%d:%02d", left / 60, left % 60))
                    .font(.title3.monospacedDigit())
                    .foregroundStyle(.secondary)
            }
            Spacer()
        }
        .accessibilityElement(children: .combine)
    }

    // MARK: Done

    private var done: some View {
        VStack(spacing: 20) {
            Spacer()
            orb
                .frame(width: 200, height: 200)
            Text("Nicely done")
                .font(.system(size: 30, weight: .bold, design: .rounded))
            Text("\(breaths) breaths with \(wispName).")
                .foregroundStyle(.secondary)
            if let habit = habits.habits.first(where: { $0.id.uuidString == habitID }) {
                Label("\(habit.emoji) \(habit.name) ticked off for today", systemImage: "checkmark.circle.fill")
                    .foregroundStyle(.green)
                    .font(.subheadline.weight(.semibold))
            }
            HStack {
                Button("Again") { start() }
                    .buttonStyle(.bordered)
                Button("Done") { dismiss() }
                    .buttonStyle(.borderedProminent)
            }
            .padding(.top, 8)
            Spacer()
        }
        .padding(24)
    }

    // MARK: Session

    private func start() {
        stop()
        breaths = 0
        scale = 0.75
        stage = .running
        endDate = Date().addingTimeInterval(Double(minutes) * 60)
        UIApplication.shared.isIdleTimerDisabled = true
        let phases = pattern.phases
        let total = Double(minutes) * 60
        let cycle = pattern.cycleSeconds
        // Whole breaths only: round the session to the nearest full cycle.
        let cycles = max(1, Int((total / cycle).rounded()))
        endDate = Date().addingTimeInterval(Double(cycles) * cycle)
        session = Task { @MainActor in
            let soft = UIImpactFeedbackGenerator(style: .soft)
            let light = UIImpactFeedbackGenerator(style: .light)
            soft.prepare()
            for _ in 0..<cycles {
                for phase in phases {
                    if Task.isCancelled { return }
                    phaseLabel = phase.label
                    soft.impactOccurred(intensity: 0.9)
                    withAnimation(.easeInOut(duration: phase.seconds)) { scale = phase.scale }
                    // A gentle tick each second: rising while breathing in, falling while breathing out.
                    let steps = Int(phase.seconds)
                    for step in 0..<steps {
                        try? await Task.sleep(nanoseconds: UInt64(phase.seconds / Double(steps) * 1_000_000_000))
                        if Task.isCancelled { return }
                        guard step < steps - 1 else { continue }
                        let progress = Double(step + 1) / Double(steps)
                        switch phase.kind {
                        case .inhale: light.impactOccurred(intensity: 0.25 + 0.45 * progress)
                        case .exhale: light.impactOccurred(intensity: 0.7 - 0.45 * progress)
                        case .holdIn, .holdOut: break
                        }
                    }
                }
                breaths += 1
            }
            finish()
        }
    }

    private func finish() {
        UIApplication.shared.isIdleTimerDisabled = false
        if let habit = habits.habits.first(where: { $0.id.uuidString == habitID }) {
            HabitStore.shared.markDone(habit.id)
        }
        UINotificationFeedbackGenerator().notificationOccurred(.success)
        withAnimation(.spring(response: 0.5, dampingFraction: 0.7)) {
            scale = 1
            stage = .done
        }
        pokedAt = Date()
    }

    private func stop() {
        session?.cancel()
        session = nil
        UIApplication.shared.isIdleTimerDisabled = false
        if stage == .running { stage = .setup }
    }
}
