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
