import Accelerate
import AVFoundation

/// What Vela worked out from listening to a song: tempo, where the beats fall, key and energy.
struct SongAnalysis: Codable, Hashable {
    /// Beats per minute (70–180).
    var bpm: Double
    /// Time of a beat, in seconds from the start of the song, folded into the first beat period.
    var beatOffset: Double
    /// 0–11 major (C…B), 12–23 minor.
    var key: Int
    /// 0 (calm) … 1 (intense), from tempo, loudness and brightness.
    var energy: Double
    /// How clear the beat is; low for ambient or rubato music.
    var confidence: Double

    var beatPeriod: Double { 60 / bpm }
    /// A steady enough beat to lock visuals to.
    var hasSteadyBeat: Bool { confidence >= 1.4 }

    var tempoText: String { "\(Int(bpm.rounded())) BPM" }
}

/// Key names and the Camelot wheel DJs use for harmonic mixing.
enum MusicalKey {
    static let pitchNames = ["C", "C♯", "D", "E♭", "E", "F", "F♯", "G", "A♭", "A", "B♭", "B"]
    private static let majorCamelot = [8, 3, 10, 5, 12, 7, 2, 9, 4, 11, 6, 1]
    private static let minorCamelot = [5, 12, 7, 2, 9, 4, 11, 6, 1, 8, 3, 10]

    static func name(_ key: Int) -> String {
        pitchNames[((key % 12) + 12) % 12] + (key < 12 ? " major" : " minor")
    }

    /// "Am", "F♯"
    static func shortName(_ key: Int) -> String {
        pitchNames[((key % 12) + 12) % 12] + (key < 12 ? "" : "m")
    }

    static func camelot(_ key: Int) -> (number: Int, minor: Bool) {
        let pc = ((key % 12) + 12) % 12
        return key < 12 ? (majorCamelot[pc], false) : (minorCamelot[pc], true)
    }

    /// "8A" (minor) / "8B" (major).
    static func camelotName(_ key: Int) -> String {
        let c = camelot(key)
        return "\(c.number)\(c.minor ? "A" : "B")"
    }

    /// Keys that blend well: the same key, its relative major/minor, or one step round the wheel.
    static func compatible(_ a: Int, _ b: Int) -> Bool {
        let x = camelot(a), y = camelot(b)
        if x.number == y.number { return true }
        guard x.minor == y.minor else { return false }
        let d = abs(x.number - y.number)
        return d == 1 || d == 11
    }

    /// Tempos close enough to flow (within 8%, counting half / double time).
    static func tempoCompatible(_ a: Double, _ b: Double) -> Bool {
        guard a > 0, b > 0 else { return false }
        for ratio in [1.0, 2.0, 0.5] where abs(a * ratio / b - 1) <= 0.08 { return true }
        return false
    }
}

/// Listens to a song (decoded to 11 kHz mono) and finds its tempo, beat position, key and energy.
/// Prototyped and checked against synthetic songs at 75–170 BPM in all keys before porting.
enum AudioAnalyzer {
    static let rate = 11_025.0
    /// The analysed stretch: up to 90 seconds, skipping the intro when the song is long enough.
    static let windowSeconds = 90.0
    /// Measured lag of the onset detector (beats land this much earlier than detected).
    private static let onsetLatency = 0.015

    static func analyze(_ url: URL) async -> SongAnalysis? {
        let asset = AVURLAsset(url: url)
        guard let track = try? await asset.loadTracks(withMediaType: .audio).first,
              let duration = try? await asset.load(.duration).seconds,
              duration.isFinite, duration >= 10 else { return nil }
        let length = min(windowSeconds, duration)
        let start = max(0, min(30, duration - length))
        guard let samples = decode(asset: asset, track: track, start: start, length: length),
              samples.count > Int(rate * 8) else { return nil }
        guard let beat = Self.tempo(samples) else { return nil }
        let tonal = Self.key(samples)
        let level = Self.energy(samples, bpm: beat.bpm, brightness: tonal.brightness)
        let period = 60 / beat.bpm
        var offset = (start + beat.firstBeat - onsetLatency).truncatingRemainder(dividingBy: period)
        if offset < 0 { offset += period }
        return SongAnalysis(bpm: beat.bpm, beatOffset: offset, key: tonal.key, energy: level, confidence: beat.confidence)
    }

    // MARK: Decoding

    private static func decode(asset: AVAsset, track: AVAssetTrack, start: Double, length: Double) -> [Float]? {
        guard let reader = try? AVAssetReader(asset: asset) else { return nil }
        reader.timeRange = CMTimeRange(start: CMTime(seconds: start, preferredTimescale: 600),
                                       duration: CMTime(seconds: length, preferredTimescale: 600))
        var layout = AudioChannelLayout()
        layout.mChannelLayoutTag = kAudioChannelLayoutTag_Mono
        let output = AVAssetReaderTrackOutput(track: track, outputSettings: [
            AVFormatIDKey: kAudioFormatLinearPCM,
            AVSampleRateKey: rate,
            AVNumberOfChannelsKey: 1,
            AVChannelLayoutKey: Data(bytes: &layout, count: MemoryLayout<AudioChannelLayout>.size),
            AVLinearPCMBitDepthKey: 32,
            AVLinearPCMIsFloatKey: true,
            AVLinearPCMIsBigEndianKey: false,
            AVLinearPCMIsNonInterleaved: false,
        ])
        output.alwaysCopiesSampleData = false
        guard reader.canAdd(output) else { return nil }
        reader.add(output)
        guard reader.startReading() else { return nil }

        var samples: [Float] = []
        samples.reserveCapacity(Int(rate * length) + 1024)
        while let buffer = output.copyNextSampleBuffer() {
            guard let block = CMSampleBufferGetDataBuffer(buffer) else { continue }
            let bytes = CMBlockBufferGetDataLength(block)
            let count = bytes / MemoryLayout<Float>.size
            guard count > 0 else { continue }
            let old = samples.count
            samples.append(contentsOf: repeatElement(0, count: count))
            let status = samples.withUnsafeMutableBytes { raw in
                CMBlockBufferCopyDataBytes(block, atOffset: 0, dataLength: count * MemoryLayout<Float>.size,
                                           destination: raw.baseAddress! + old * MemoryLayout<Float>.size)
            }
            if status != kCMBlockBufferNoErr { samples.removeLast(count) }
        }
        return reader.status == .failed ? nil : samples
    }

    // MARK: FFT

    /// Windowed magnitude spectrum of fixed-size frames.
    private final class Spectrum {
        let n: Int
        private let log2n: vDSP_Length
        private let setup: FFTSetup
        private let window: [Float]
        private var windowed: [Float]
        private var real: [Float]
        private var imag: [Float]

        init?(n: Int) {
            self.n = n
            log2n = vDSP_Length(log2(Double(n)).rounded())
            guard let setup = vDSP_create_fftsetup(log2n, FFTRadix(kFFTRadix2)) else { return nil }
            self.setup = setup
            var hann = [Float](repeating: 0, count: n)
            vDSP_hann_window(&hann, vDSP_Length(n), Int32(vDSP_HANN_NORM))
            window = hann
            windowed = [Float](repeating: 0, count: n)
            real = [Float](repeating: 0, count: n / 2)
            imag = [Float](repeating: 0, count: n / 2)
        }

        deinit { vDSP_destroy_fftsetup(setup) }

        /// Magnitudes of bins 0..<n/2 for `samples[start..<start+n]`.
        func magnitudes(_ samples: [Float], start: Int, into out: inout [Float]) {
            let half = n / 2
            if out.count != half { out = [Float](repeating: 0, count: half) }
            samples.withUnsafeBufferPointer { src in
                vDSP_vmul(src.baseAddress! + start, 1, window, 1, &windowed, 1, vDSP_Length(n))
            }
            let setup = self.setup, log2n = self.log2n
            real.withUnsafeMutableBufferPointer { realPtr in
                imag.withUnsafeMutableBufferPointer { imagPtr in
                    var split = DSPSplitComplex(realp: realPtr.baseAddress!, imagp: imagPtr.baseAddress!)
                    windowed.withUnsafeBufferPointer { input in
                        input.baseAddress!.withMemoryRebound(to: DSPComplex.self, capacity: half) { complex in
                            vDSP_ctoz(complex, 2, &split, 1, vDSP_Length(half))
                        }
                    }
                    vDSP_fft_zrip(setup, &split, 1, log2n, FFTDirection(FFT_FORWARD))
                    vDSP_zvabs(&split, 1, &out, 1, vDSP_Length(half))
                }
            }
            out[0] = 0   // packed DC / Nyquist
        }
    }

    // MARK: Tempo

    /// Onset strength (spectral flux of the low band, where kicks and snares live) → autocorrelation
    /// with a gentle preference for ~115 BPM and an octave check → then tempo and beat position are
    /// fine-tuned together by fitting a beat grid to the strongest hits.
    static func tempo(_ x: [Float]) -> (bpm: Double, firstBeat: Double, confidence: Double)? {
        let n = 1024, hop = 256
        guard x.count > n * 4, let fft = Spectrum(n: n) else { return nil }
        let frames = (x.count - n) / hop
        let top = Int(1500.0 * Double(n) / rate)
        var flux = [Double](repeating: 0, count: frames)
        var mag: [Float] = []
        var prev = [Float](repeating: 0, count: top)
        var cur = [Float](repeating: 0, count: top)
        for f in 0..<frames {
            fft.magnitudes(x, start: f * hop, into: &mag)
            var s = 0.0
            for k in 1..<top {
                let v = sqrtf(mag[k])
                cur[k] = v
                if f > 0 { s += Double(max(0, v - prev[k])) }
            }
            flux[f] = s
            swap(&prev, &cur)
        }

        // Remove the slow trend (local mean over ~0.5 s) and keep the rises.
        let win = 11
        var env = [Double](repeating: 0, count: frames)
        var running = 0.0
        var lo = 0, hi = -1
        for f in 0..<frames {
            let newLo = max(0, f - win), newHi = min(frames - 1, f + win)
            while hi < newHi { hi += 1; running += flux[hi] }
            while lo < newLo { running -= flux[lo]; lo += 1 }
            env[f] = max(0, flux[f] - running / Double(hi - lo + 1))
        }

        let fps = rate / Double(hop)
        let minLag = Int((fps * 60 / 200).rounded(.down))
        let maxLag = Int((fps * 60 / 60).rounded(.up))
        guard frames > maxLag * 4 else { return nil }
        var acf = [Double](repeating: 0, count: maxLag + 2)
        for lag in (minLag - 1)...(maxLag + 1) {
            var s = 0.0
            env.withUnsafeBufferPointer { e in
                for f in 0..<(frames - lag) { s += e[f] * e[f + lag] }
            }
            acf[lag] = s / Double(frames - lag)
        }

        var best = minLag
        var bestScore = -Double.infinity
        for lag in minLag...maxLag {
            let bpm = fps * 60 / Double(lag)
            let prior = exp(-0.5 * pow(log2(bpm / 115), 2))
            let harmonic = 2 * lag <= maxLag + 1 ? 0.5 * acf[2 * lag] : 0
            let score = (acf[lag] + harmonic) * prior
            if score > bestScore { bestScore = score; best = lag }
        }
        // Octave check: off-beat hats can make a song look twice as fast (and the reverse).
        if 2 * best <= maxLag, acf[2 * best] > acf[best] * 1.05 {
            best *= 2
        } else if best % 2 == 0, best / 2 >= minLag, acf[best / 2] > acf[best] * 1.15 {
            best /= 2
        }
        let y0 = acf[best - 1], y1 = acf[best], y2 = acf[best + 1]
        let denom = y0 - 2 * y1 + y2
        let offset = abs(denom) > 1e-12 ? 0.5 * (y0 - y2) / denom : 0
        var bpm = fps * 60 / (Double(best) + max(-0.5, min(0.5, offset)))
        while bpm < 70 { bpm *= 2 }
        while bpm > 180 { bpm /= 2 }
        let period = fps * 60 / bpm

        // A tiny tempo error drifts a long way over a song, so search tempo (±1.5%) and phase together.
        var bestPeriod = period, bestPhase = 0.0, gridScore = -Double.infinity
        env.withUnsafeBufferPointer { e in
            for step in -30...30 {
                let p = period * (1 + Double(step) * 0.0005)
                var ph = 0.0
                while ph < p {
                    var s = 0.0
                    var pos = ph
                    while pos < Double(frames - 1) {
                        let i0 = Int(pos), fr = pos - Double(i0)
                        s += e[i0] * (1 - fr) + e[i0 + 1] * fr
                        pos += p
                    }
                    if s > gridScore { gridScore = s; bestPeriod = p; bestPhase = ph }
                    ph += 0.5
                }
            }
        }
        let mean = acf[minLag...maxLag].reduce(0, +) / Double(maxLag - minLag + 1)
        let confidence = mean > 0 ? acf[best] / mean : 0
        return (fps * 60 / bestPeriod, bestPhase * Double(hop) / rate + Double(n) / 2 / rate, confidence)
    }

    // MARK: Key

    private static let majorProfile: [Double] = [6.35, 2.23, 3.48, 2.33, 4.38, 4.09, 2.52, 5.19, 2.39, 3.66, 2.29, 2.88]
    private static let minorProfile: [Double] = [6.33, 2.68, 3.52, 5.38, 2.60, 3.53, 2.54, 4.75, 3.98, 2.69, 3.34, 3.17]

    /// Chroma (energy per pitch class, 55 Hz–2 kHz) matched against the Krumhansl key profiles.
    static func key(_ x: [Float]) -> (key: Int, brightness: Double) {
        let n = 4096, hop = 2048
        guard let fft = Spectrum(n: n) else { return (0, 0) }
        var pitchClass = [Int](repeating: -1, count: n / 2)
        for k in 1..<(n / 2) {
            let f = Double(k) * rate / Double(n)
            guard f >= 55, f <= 2000 else { continue }
            pitchClass[k] = ((Int((12 * log2(f / 440) + 69).rounded()) % 12) + 12) % 12
        }
        var chroma = [Double](repeating: 0, count: 12)
        var mag: [Float] = []
        var weighted = 0.0, total = 0.0
        var start = 0
        while start + n <= x.count {
            fft.magnitudes(x, start: start, into: &mag)
            for k in 1..<(n / 2) {
                let m = Double(mag[k])
                weighted += m * Double(k) * rate / Double(n)
                total += m
                if pitchClass[k] >= 0 { chroma[pitchClass[k]] += m }
            }
            start += hop
        }
        var bestKey = 0, bestR = -Double.infinity
        for mode in 0..<2 {
            let profile = mode == 0 ? majorProfile : minorProfile
            for root in 0..<12 {
                var p = [Double](repeating: 0, count: 12)
                for i in 0..<12 { p[(i + root) % 12] = profile[i] }
                let r = pearson(chroma, p)
                if r > bestR { bestR = r; bestKey = root + 12 * mode }
            }
        }
        return (bestKey, total > 0 ? weighted / total : 0)
    }

    private static func pearson(_ a: [Double], _ b: [Double]) -> Double {
        let ma = a.reduce(0, +) / 12, mb = b.reduce(0, +) / 12
        var s = 0.0, sa = 0.0, sb = 0.0
        for i in 0..<12 {
            s += (a[i] - ma) * (b[i] - mb)
            sa += (a[i] - ma) * (a[i] - ma)
            sb += (b[i] - mb) * (b[i] - mb)
        }
        return s / sqrt(sa * sb + 1e-12)
    }

    // MARK: Energy

    /// Faster, louder and brighter = more energy.
    static func energy(_ x: [Float], bpm: Double, brightness: Double) -> Double {
        var rms: Float = 0
        vDSP_rmsqv(x, 1, &rms, vDSP_Length(x.count))
        let db = 20 * log10(max(Double(rms), 1e-6))
        func clamp(_ v: Double) -> Double { max(0, min(1, v)) }
        let tempoScore = clamp((bpm - 70) / 100)
        let loudScore = clamp((db + 30) / 22)
        let brightScore = clamp((brightness - 250) / 1250)
        return clamp(0.4 * tempoScore + 0.4 * loudScore + 0.2 * brightScore)
    }
}
