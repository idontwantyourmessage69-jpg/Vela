import SwiftUI

/// Five-band equalizer with presets. Changes apply live.
struct EqualizerView: View {
    @EnvironmentObject private var player: PlayerController
    @AppStorage("eqEnabled") private var enabled = false
    @AppStorage("eqGains") private var gainsText = "0,0,0,0,0"
    @State private var gains: [Double] = [0, 0, 0, 0, 0]

    private static let labels = ["60", "230", "910", "3.6k", "14k"]
    static let presets: [(name: String, gains: [Double])] = [
        ("Flat", [0, 0, 0, 0, 0]),
        ("Bass Boost", [6, 4, 0, 0, 0]),
        ("Treble Boost", [0, 0, 0, 3, 6]),
        ("Vocal", [-2, 0, 3, 4, 1]),
        ("Loudness", [5, 2, -1, 2, 5]),
        ("Acoustic", [3, 1, 1, 2, 3]),
        ("Electronic", [5, 3, 0, 2, 4]),
        ("Late Night", [-3, 0, 2, 1, -2]),
    ]

    var body: some View {
        Form {
            Section {
                Toggle("Equalizer", isOn: $enabled)
            } footer: {
                Text("Shapes the sound of songs on your phone. Streams from YouTube that play as HLS aren't affected.")
            }

            Section("Presets") {
                ScrollView(.horizontal, showsIndicators: false) {
                    HStack(spacing: 8) {
                        ForEach(Self.presets, id: \.name) { preset in
                            Button(preset.name) {
                                withAnimation { gains = preset.gains }
                                enabled = true
                                commit()
                            }
                            .buttonStyle(.bordered)
                            .tint(gains == preset.gains ? .listenAccent : .secondary)
                            .font(.subheadline)
                        }
                    }
                    .padding(.vertical, 4)
                }
            }

            Section("Bands (dB)") {
                HStack(alignment: .bottom, spacing: 0) {
                    ForEach(0..<5, id: \.self) { band in
                        VStack(spacing: 8) {
                            Text(String(format: "%+.0f", gains[band]))
                                .font(.caption.monospacedDigit())
                                .foregroundStyle(.secondary)
                            Slider(value: $gains[band], in: -12...12, step: 1, onEditingChanged: { editing in
                                if !editing { commit() }
                            })
                            .rotationEffect(.degrees(-90))
                            .frame(width: 170)
                            .frame(width: 44, height: 170)
                            Text(Self.labels[band])
                                .font(.caption.weight(.semibold))
                        }
                        .frame(maxWidth: .infinity)
                    }
                }
                .padding(.vertical, 8)
                .disabled(!enabled)
                .opacity(enabled ? 1 : 0.45)
            }
        }
        .navigationTitle("Equalizer")
        .navigationBarTitleDisplayMode(.inline)
        .tint(.listenAccent)
        .onAppear {
            let saved = gainsText.split(separator: ",").map { Double($0) ?? 0 }
            gains = Array((saved + [0, 0, 0, 0, 0]).prefix(5))
        }
        .onChange(of: enabled) { _ in commit() }
    }

    private func commit() {
        gainsText = gains.map { String(Int($0)) }.joined(separator: ",")
        player.applyEqualizer()
    }
}

/// Playback section of Listen's settings.
struct PlaybackSettingsSection: View {
    @EnvironmentObject private var player: PlayerController
    @AppStorage("volumeLeveling") private var leveling = true
    @AppStorage("crossfadeSeconds") private var crossfade = 0
    @AppStorage("eqEnabled") private var eqEnabled = false
    @AppStorage("smartShuffle") private var smartShuffle = true

    var body: some View {
        Section {
            NavigationLink {
                ShuffleSettingsView()
            } label: {
                LabeledContent("Shuffle", value: smartShuffle ? "Smart" : "Random")
            }
            NavigationLink {
                EqualizerView()
            } label: {
                LabeledContent("Equalizer", value: eqEnabled ? "On" : "Off")
            }
            Toggle("Volume Levelling", isOn: $leveling)
                .onChange(of: leveling) { _ in player.applyLevelingSetting() }
            Picker("Crossfade", selection: $crossfade) {
                Text("Off (gapless)").tag(0)
                ForEach([2, 4, 6, 8, 10, 12], id: \.self) { Text("\($0) seconds").tag($0) }
            }
        } header: {
            Text("Playback")
        } footer: {
            Text("Volume levelling measures each song once and evens out loudness. Crossfade blends the end of one song into the next; with it off, the next song is loaded early so it starts without a gap. Both apply to songs saved on your phone.")
        }
    }
}

// MARK: - Speed

/// Now Playing › speed: slowed, normal, sped up or nightcore.
struct SpeedSheet: View {
    @EnvironmentObject private var player: PlayerController
    /// Shown as a page inside Now Playing rather than as its own sheet.
    var embedded = false

    private struct Preset: Identifiable {
        let name: String
        let speed: Double
        let keepPitch: Bool?
        var reverb: Double? = nil
        var id: String { name }
    }

    private static let presets = [
        Preset(name: "Slowed", speed: 0.85, keepPitch: false),
        Preset(name: "Normal", speed: 1, keepPitch: nil, reverb: 0),
        Preset(name: "Sped Up", speed: 1.15, keepPitch: false),
        Preset(name: "Nightcore", speed: 1.25, keepPitch: false),
    ]

    static func reverbName(_ amount: Double) -> String {
        switch amount {
        case ..<0.01: return "Off"
        case ..<0.3: return "Small Room"
        case ..<0.6: return "Hall"
        case ..<0.85: return "Big Hall"
        default: return "Cathedral"
        }
    }

    static func modeName(speed: Double, keepPitch: Bool) -> String {
        if speed < 0.98 { return keepPitch ? "Slower" : "Slowed" }
        if speed > 1.02 {
            if keepPitch { return "Faster" }
            return speed >= 1.2 ? "Nightcore" : "Sped Up"
        }
        return "Normal"
    }

    var body: some View {
        let accent = Color.listenAccent
        VStack(spacing: 18) {
            VStack(spacing: 2) {
                Text(String(format: "%.2f\u{00D7}", player.speed))
                    .font(.system(size: 40, weight: .bold, design: .rounded).monospacedDigit())
                Text(Self.modeName(speed: player.speed, keepPitch: player.keepPitch) + (player.reverb > 0.005 ? " + Reverb" : "") + (player.bassBoost > 0 ? " + Bass" : ""))
                    .font(.subheadline.weight(.semibold))
                    .foregroundStyle(accent)
                let original = abs(player.speed - 1) < 0.001 && player.reverb < 0.005 && !player.keepPitch && player.bassBoost == 0
                Button {
                    Haptics.tap()
                    player.setSpeed(1)
                    player.setReverb(0)
                    player.setBassBoost(0)
                    player.setKeepPitch(false)
                } label: {
                    Label("Reset to Original", systemImage: "arrow.counterclockwise")
                        .font(.caption.weight(.semibold))
                        .padding(.horizontal, 12)
                        .padding(.vertical, 6)
                        .foregroundStyle(original ? Color.secondary : Color.white)
                        .background(Capsule().fill(Color.white.opacity(original ? 0.05 : 0.15)))
                }
                .buttonStyle(.plain)
                .disabled(original)
                .padding(.top, 6)
            }
            .padding(.top, 8)

            HStack(spacing: 10) {
                Image(systemName: "tortoise.fill").foregroundStyle(.secondary)
                Slider(value: Binding(get: { player.speed }, set: { player.setSpeed($0) }), in: 0.75...1.25, step: 0.05)
                    .tint(accent)
                Image(systemName: "hare.fill").foregroundStyle(.secondary)
            }

            HStack(spacing: 8) {
                ForEach(Self.presets) { preset in
                    let on = abs(player.speed - preset.speed) < 0.001 && (preset.keepPitch == nil || preset.keepPitch == player.keepPitch)
                    Button {
                        Haptics.tap()
                        if let keep = preset.keepPitch { player.setKeepPitch(keep) }
                        if let reverb = preset.reverb { player.setReverb(reverb) }
                        player.setSpeed(preset.speed)
                    } label: {
                        Text(preset.name)
                            .font(.caption.weight(.semibold))
                            .lineLimit(1)
                            .minimumScaleFactor(0.8)
                            .frame(maxWidth: .infinity)
                            .padding(.vertical, 8)
                            .foregroundStyle(on ? Color.black : Color.white)
                            .background(Capsule().fill(on ? accent : Color.white.opacity(0.12)))
                    }
                    .buttonStyle(.plain)
                }
            }

            VStack(spacing: 6) {
                HStack {
                    Text("Reverb").font(.subheadline.weight(.semibold))
                    Spacer()
                    Text(Self.reverbName(player.reverb))
                        .font(.subheadline)
                        .foregroundStyle(player.reverb > 0.005 ? accent : .secondary)
                }
                HStack(spacing: 10) {
                    Image(systemName: "square").foregroundStyle(.secondary)
                    Slider(value: Binding(get: { player.reverb }, set: { player.setReverb($0) }), in: 0...1, step: 0.05)
                        .tint(accent)
                    Image(systemName: "building.columns.fill").foregroundStyle(.secondary)
                }
            }

            VStack(spacing: 6) {
                HStack {
                    Text("Bass Boost").font(.subheadline.weight(.semibold))
                    Spacer()
                }
                Picker("Bass Boost", selection: Binding(get: { player.bassBoost }, set: { Haptics.tap(); player.setBassBoost($0) })) {
                    Text("Off").tag(0)
                    Text("Light").tag(1)
                    Text("Medium").tag(2)
                    Text("Heavy").tag(3)
                }
                .pickerStyle(.segmented)
            }

            let slowedReverb = abs(player.speed - 0.85) < 0.001 && !player.keepPitch && player.reverb >= 0.45
            Button {
                Haptics.tap()
                if slowedReverb {
                    player.setSpeed(1)
                    player.setReverb(0)
                } else {
                    player.setKeepPitch(false)
                    player.setSpeed(0.85)
                    player.setReverb(0.55)
                }
            } label: {
                Label("Slowed + Reverb", systemImage: "moon.stars.fill")
                    .font(.subheadline.weight(.semibold))
                    .frame(maxWidth: .infinity)
                    .padding(.vertical, 10)
                    .foregroundStyle(slowedReverb ? Color.black : Color.white)
                    .background(Capsule().fill(slowedReverb ? accent : Color.white.opacity(0.12)))
            }
            .buttonStyle(.plain)

            Toggle("Keep Original Pitch", isOn: Binding(get: { player.keepPitch }, set: { player.setKeepPitch($0) }))

            Text("With the pitch following the speed, slower sounds deeper and faster sounds higher, like a record. Keep Original Pitch only changes the tempo. Reverb goes from a small room to a cathedral, and Bass Boost lifts the lows; both work on songs in your library, not streams. Everything stays until you change it; Wisp moves to match.")
                .font(.footnote)
                .foregroundStyle(.secondary)
                .frame(maxWidth: .infinity, alignment: .leading)
            Spacer(minLength: 0)
        }
        .padding(20)
        .modifier(SpeedSheetSizing(active: !embedded))
    }
}

/// Sheet height for the sound controls (only when they are their own sheet; inside Now Playing
/// it would resize Now Playing itself).
private struct SpeedSheetSizing: ViewModifier {
    let active: Bool

    func body(content: Content) -> some View {
        if active {
            content
                .presentationDetents([.height(680), .large])
                .presentationDragIndicator(.visible)
        } else {
            content
        }
    }
}