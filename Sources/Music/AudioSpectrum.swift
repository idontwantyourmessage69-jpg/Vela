import Accelerate
import AVFoundation
import MediaToolbox

/// Live frequency bands of whatever the player is outputting, for the visualizer.
///
/// An MTAudioProcessingTap is attached to each AVPlayerItem; it hands us the
/// decoded PCM on the audio thread, where we run a 1024-point FFT and fold the
/// bins into `bandCount` log-spaced bands (bass on the left, treble on the right).
/// The visualizer polls `snapshot()` every frame; nothing here touches SwiftUI.
final class AudioSpectrum {
    static let bandCount = 48

    private static let fftSize = 1024
    private static let log2n = vDSP_Length(10)

    fileprivate var sampleRate: Float = 44_100

    private let lock = NSLock()
    private var bands = [Float](repeating: 0, count: AudioSpectrum.bandCount)
    private var lastUpdate: CFAbsoluteTime = 0
    /// When a visualizer (or beat haptics) last asked for bands. With nobody watching
    /// (phone locked, Vela in the background, no visualizer on screen) the FFT is skipped.
    private var lastRequested: CFAbsoluteTime = CFAbsoluteTimeGetCurrent()

    fileprivate var someoneWatching: Bool {
        lock.lock()
        defer { lock.unlock() }
        return CFAbsoluteTimeGetCurrent() - lastRequested < 1.5
    }
    /// Slowly-decaying loudest band, used as automatic gain so quiet and loud tracks both fill the visual.
    private var peak: Float = 0.35

    private let fftSetup: FFTSetup?
    private var window = [Float](repeating: 0, count: AudioSpectrum.fftSize)
    private var real = [Float](repeating: 0, count: AudioSpectrum.fftSize / 2)
    private var imag = [Float](repeating: 0, count: AudioSpectrum.fftSize / 2)

    init() {
        fftSetup = vDSP_create_fftsetup(Self.log2n, FFTRadix(kFFTRadix2))
        vDSP_hann_window(&window, vDSP_Length(Self.fftSize), Int32(vDSP_HANN_NORM))
    }

    deinit {
        if let fftSetup { vDSP_destroy_fftsetup(fftSetup) }
    }

    /// Latest bands (0...1), or nil if no audio has arrived recently (paused, or the tap isn't attached).
    func snapshot() -> [Float]? {
        lock.lock()
        defer { lock.unlock() }
        lastRequested = CFAbsoluteTimeGetCurrent()
        guard CFAbsoluteTimeGetCurrent() - lastUpdate < 0.25 else { return nil }
        return bands
    }

    // MARK: - Attaching to a player item

    /// Builds an audio mix that routes `track` through the tap, and returns the song's own tap handle
    /// (its levelling gain can be adjusted later). The newest tap becomes the one the visualizer follows.
    func makeAudioMix(for track: AVAssetTrack, gain: Float = 1) -> (mix: AVAudioMix, handle: AudioTapHandle)? {
        let handle = AudioTapHandle(owner: self, gain: gain)
        var callbacks = MTAudioProcessingTapCallbacks(
            version: kMTAudioProcessingTapCallbacksVersion_0,
            clientInfo: UnsafeMutableRawPointer(Unmanaged.passRetained(handle).toOpaque()),
            init: tapInit,
            finalize: tapFinalize,
            prepare: tapPrepare,
            unprepare: nil,
            process: tapProcess
        )
        var tapRef: Unmanaged<MTAudioProcessingTap>?
        let status = MTAudioProcessingTapCreate(kCFAllocatorDefault, &callbacks, kMTAudioProcessingTapCreationFlag_PostEffects, &tapRef)
        // Create returns +1; the audio mix parameters keep their own reference.
        guard status == noErr, let tap = tapRef?.takeRetainedValue() else {
            Unmanaged.passUnretained(handle).release()
            return nil
        }

        let parameters = AVMutableAudioMixInputParameters(track: track)
        parameters.audioTapProcessor = tap
        let mix = AVMutableAudioMix()
        mix.inputParameters = [parameters]
        return (mix, handle)
    }

    /// Makes `handle`'s song the one the visualizer follows (call when it becomes the current song).
    func makePrimary(_ handle: AudioTapHandle) {
        primary = handle
    }

    /// The tap the visualizer follows (the newest song, e.g. the incoming one during a crossfade).
    fileprivate weak var primary: AudioTapHandle?

    // MARK: - Equalizer settings (read on the audio thread)

    /// 60 Hz, 230 Hz, 910 Hz, 3.6 kHz, 14 kHz.
    static let eqFrequencies: [Double] = [60, 230, 910, 3_600, 14_000]
    private var eqGains: [Float] = [0, 0, 0, 0, 0]
    private var eqEnabled = false
    private var eqVersion = 0

    func setEqualizer(enabled: Bool, gains: [Float]) {
        lock.lock()
        eqEnabled = enabled
        eqGains = Array((gains + [0, 0, 0, 0, 0]).prefix(5))
        eqVersion += 1
        lock.unlock()
    }

    // MARK: - Reverb setting (read on the audio thread)

    /// 0 = off, 1 = a big hall. Kept between launches under "playbackReverb".
    private var reverbAmount: Float = Float(min(1, max(0, UserDefaults.standard.double(forKey: "playbackReverb"))))

    func setReverb(_ amount: Float) {
        lock.lock()
        reverbAmount = min(1, max(0, amount))
        lock.unlock()
    }

    /// Bass boost: 0 off, 1 light (+4 dB), 2 medium (+7 dB), 3 heavy (+10 dB). Key "bassBoost".
    private var bassLevel: Int = min(3, max(0, UserDefaults.standard.integer(forKey: "bassBoost")))
    static let bassDecibels: [Float] = [0, 4, 7, 10]

    func setBassBoost(_ level: Int) {
        lock.lock()
        bassLevel = min(3, max(0, level))
        lock.unlock()
    }

    fileprivate func bassSnapshot() -> Int {
        lock.lock()
        defer { lock.unlock() }
        return bassLevel
    }

    fileprivate func reverbSnapshot() -> Float {
        lock.lock()
        defer { lock.unlock() }
        return reverbAmount
    }

    fileprivate func eqSnapshot() -> (enabled: Bool, gains: [Float], version: Int) {
        lock.lock()
        defer { lock.unlock() }
        return (eqEnabled, eqGains, eqVersion)
    }

    // MARK: - Analysis (audio thread)

    fileprivate func analyze(_ samples: UnsafePointer<Float>, frames: Int, stride: Int) {
        guard let fftSetup, frames > 0 else { return }
        let n = Self.fftSize
        let half = n / 2

        var frame = [Float](repeating: 0, count: n)
        let count = min(frames, n)
        for i in 0..<count { frame[i] = samples[i * stride] }

        var windowed = [Float](repeating: 0, count: n)
        vDSP_vmul(frame, 1, window, 1, &windowed, 1, vDSP_Length(n))

        var magnitudes = [Float](repeating: 0, count: half)
        real.withUnsafeMutableBufferPointer { realPtr in
            imag.withUnsafeMutableBufferPointer { imagPtr in
                var split = DSPSplitComplex(realp: realPtr.baseAddress!, imagp: imagPtr.baseAddress!)
                windowed.withUnsafeBufferPointer { input in
                    input.baseAddress!.withMemoryRebound(to: DSPComplex.self, capacity: half) { complex in
                        vDSP_ctoz(complex, 2, &split, 1, vDSP_Length(half))
                    }
                }
                vDSP_fft_zrip(fftSetup, &split, 1, Self.log2n, FFTDirection(FFT_FORWARD))
                vDSP_zvmags(&split, 1, &magnitudes, 1, vDSP_Length(half))
            }
        }

        // Fold bins into log-spaced bands from 40 Hz to 16 kHz.
        let bandCount = Self.bandCount
        let binHz = sampleRate / Float(n)
        let low: Float = 40
        let high: Float = min(16_000, sampleRate / 2)
        var fresh = [Float](repeating: 0, count: bandCount)
        var loudest: Float = 0
        for b in 0..<bandCount {
            let f0 = low * powf(high / low, Float(b) / Float(bandCount))
            let f1 = low * powf(high / low, Float(b + 1) / Float(bandCount))
            let i0 = max(1, Int(f0 / binHz))
            let i1 = min(half - 1, max(i0, Int(f1 / binHz)))
            var sum: Float = 0
            for i in i0...i1 { sum += magnitudes[i] }
            let mean = sum / Float(i1 - i0 + 1)
            // Decibels, with a gentle lift for the treble (music is bass-heavy).
            let db = 10 * log10f(mean + 1e-9) + Float(b) * 0.35
            let level = max(0, (db - 5) / 45)
            fresh[b] = level
            loudest = max(loudest, level)
        }

        lock.lock()
        peak = max(loudest, peak * 0.995, 0.25)
        for b in 0..<bandCount { bands[b] = min(1, fresh[b] / peak) }
        lastUpdate = CFAbsoluteTimeGetCurrent()
        lock.unlock()
    }
}

// MARK: - Per-song processing

/// One song's tap: its equalizer filter state and levelling gain. Two can run at once during a crossfade.
final class AudioTapHandle {
    fileprivate unowned let owner: AudioSpectrum
    /// Volume levelling multiplier for this song (written from the main thread, read on the audio thread).
    var gain: Float
    fileprivate var sampleRate: Double = 44_100

    private var eqSetup: vDSP_biquad_Setup?
    private var builtVersion = -1
    private var delays: [[Float]] = []
    /// One reverb per channel, made when first needed.
    private var reverbs: [Freeverb] = []
    /// Eases toward the setting so moving the slider (or turning it off) never clicks.
    private var reverbLevel: Float = 0
    /// Bass boost: one low-shelf filter per channel, rebuilt when the level changes.
    private var bassSetup: vDSP_biquad_Setup?
    private var bassBuilt = 0
    private var bassDelays: [[Float]] = []

    fileprivate init(owner: AudioSpectrum, gain: Float) {
        self.owner = owner
        self.gain = gain
    }

    deinit {
        if let eqSetup { vDSP_biquad_DestroySetup(eqSetup) }
        if let bassSetup { vDSP_biquad_DestroySetup(bassSetup) }
    }

    fileprivate func process(_ list: UnsafeMutablePointer<AudioBufferList>, frames: Int) {
        let buffers = UnsafeMutableAudioBufferListPointer(list)
        let eq = owner.eqSnapshot()
        if eq.enabled && eq.version != builtVersion {
            rebuildEqualizer(gains: eq.gains)
            builtVersion = eq.version
        }
        let level = gain
        let reverbTarget = owner.reverbSnapshot()
        reverbLevel += (reverbTarget - reverbLevel) * 0.25
        if reverbTarget == 0 && reverbLevel < 0.002 { reverbLevel = 0 }
        let reverbOn = reverbLevel > 0
        var reverbChannel = 0
        let bass = owner.bassSnapshot()
        if bass != bassBuilt {
            rebuildBass(level: bass)
            bassBuilt = bass
        }
        let bassOn = bass > 0 && bassSetup != nil
        var bassChannel = 0

        for (index, buffer) in buffers.enumerated() {
            guard let data = buffer.mData else { continue }
            let channels = max(1, Int(buffer.mNumberChannels))
            let count = min(frames * channels, Int(buffer.mDataByteSize) / MemoryLayout<Float>.size)
            guard count > 0 else { continue }
            let samples = data.assumingMemoryBound(to: Float.self)

            // Equalizer (one channel per buffer; interleaved audio is left as is).
            if eq.enabled, channels == 1, let eqSetup {
                while delays.count <= index { delays.append([Float](repeating: 0, count: 2 * 5 + 2)) }
                delays[index].withUnsafeMutableBufferPointer { delay in
                    vDSP_biquad(eqSetup, delay.baseAddress!, samples, 1, samples, 1, vDSP_Length(count))
                }
            }
            // Bass boost, with a little headroom so the boosted lows don't clip as much.
            if bassOn, let bassSetup {
                let perChannel = count / channels
                var headroom = powf(10, -AudioSpectrum.bassDecibels[bass] * 0.5 / 20)
                for c in 0..<channels {
                    while bassDelays.count <= bassChannel { bassDelays.append([Float](repeating: 0, count: 4)) }
                    bassDelays[bassChannel].withUnsafeMutableBufferPointer { delay in
                        vDSP_biquad(bassSetup, delay.baseAddress!, samples + c, vDSP_Stride(channels),
                                    samples + c, vDSP_Stride(channels), vDSP_Length(perChannel))
                    }
                    vDSP_vsmul(samples + c, vDSP_Stride(channels), &headroom, samples + c, vDSP_Stride(channels), vDSP_Length(perChannel))
                    bassChannel += 1
                }
            }
            // Volume levelling.
            if abs(level - 1) > 0.01 {
                var g = level
                vDSP_vsmul(samples, 1, &g, samples, 1, vDSP_Length(count))
            }
            // Reverb (each channel gets its own, slightly different, for a wide stereo sound).
            if reverbOn {
                let rate = sampleRate
                for c in 0..<channels {
                    if reverbs.count <= reverbChannel {
                        reverbs.append(Freeverb(sampleRate: rate, spread: reverbs.count % 2 == 1))
                    }
                    reverbs[reverbChannel].process(samples + c, frames: count / channels, stride: channels, amount: reverbLevel)
                    reverbChannel += 1
                }
            }
            // Keep boosted audio from distorting.
            if eq.enabled || level > 1 || reverbOn || bassOn {
                var low: Float = -1
                var high: Float = 1
                vDSP_vclip(samples, 1, &low, &high, samples, 1, vDSP_Length(count))
            }
        }

        // Only the newest song feeds the visualizer.
        if owner.primary === self, owner.someoneWatching, let first = buffers.first, let data = first.mData {
            let channels = max(1, Int(first.mNumberChannels))
            let available = Int(first.mDataByteSize) / MemoryLayout<Float>.size / channels
            owner.sampleRate = Float(sampleRate)
            owner.analyze(data.assumingMemoryBound(to: Float.self), frames: min(frames, available), stride: channels)
        }
    }

    /// A low shelf at 100 Hz (Audio EQ Cookbook, slope 1).
    private func rebuildBass(level: Int) {
        if let bassSetup { vDSP_biquad_DestroySetup(bassSetup) }
        bassSetup = nil
        for i in bassDelays.indices { bassDelays[i] = [Float](repeating: 0, count: 4) }
        guard level > 0 else { return }
        let a = pow(10, Double(AudioSpectrum.bassDecibels[min(3, level)]) / 40)
        let w0 = 2 * Double.pi * 100 / sampleRate
        let cosW = cos(w0)
        let alpha = sin(w0) / 2 * sqrt(2)
        let rootA = sqrt(a)
        let b0 = a * ((a + 1) - (a - 1) * cosW + 2 * rootA * alpha)
        let b1 = 2 * a * ((a - 1) - (a + 1) * cosW)
        let b2 = a * ((a + 1) - (a - 1) * cosW - 2 * rootA * alpha)
        let a0 = (a + 1) + (a - 1) * cosW + 2 * rootA * alpha
        let a1 = -2 * ((a - 1) + (a + 1) * cosW)
        let a2 = (a + 1) + (a - 1) * cosW - 2 * rootA * alpha
        let coefficients = [b0 / a0, b1 / a0, b2 / a0, a1 / a0, a2 / a0]
        bassSetup = coefficients.withUnsafeBufferPointer { vDSP_biquad_CreateSetup($0.baseAddress!, 1) }
    }

    /// Five filters in a row (low shelf, three peaks, high shelf), from the Audio EQ Cookbook.
    private func rebuildEqualizer(gains: [Float]) {
        if let eqSetup { vDSP_biquad_DestroySetup(eqSetup) }
        var coefficients: [Double] = []
        let nyquistSafe = sampleRate * 0.45
        for (i, frequency) in AudioSpectrum.eqFrequencies.enumerated() {
            let f = min(frequency, nyquistSafe)
            let a = pow(10, Double(gains[i]) / 40)
            let w0 = 2 * Double.pi * f / sampleRate
            let cosW = cos(w0)
            let sinW = sin(w0)
            var b0 = 1.0, b1 = 0.0, b2 = 0.0, a0 = 1.0, a1 = 0.0, a2 = 0.0
            if i == 0 || i == 4 {
                let alpha = sinW / 2 * sqrt(2)
                let rootA = sqrt(a)
                if i == 0 { // low shelf
                    b0 = a * ((a + 1) - (a - 1) * cosW + 2 * rootA * alpha)
                    b1 = 2 * a * ((a - 1) - (a + 1) * cosW)
                    b2 = a * ((a + 1) - (a - 1) * cosW - 2 * rootA * alpha)
                    a0 = (a + 1) + (a - 1) * cosW + 2 * rootA * alpha
                    a1 = -2 * ((a - 1) + (a + 1) * cosW)
                    a2 = (a + 1) + (a - 1) * cosW - 2 * rootA * alpha
                } else { // high shelf
                    b0 = a * ((a + 1) + (a - 1) * cosW + 2 * rootA * alpha)
                    b1 = -2 * a * ((a - 1) + (a + 1) * cosW)
                    b2 = a * ((a + 1) + (a - 1) * cosW - 2 * rootA * alpha)
                    a0 = (a + 1) - (a - 1) * cosW + 2 * rootA * alpha
                    a1 = 2 * ((a - 1) - (a + 1) * cosW)
                    a2 = (a + 1) - (a - 1) * cosW - 2 * rootA * alpha
                }
            } else { // peak, Q = 1
                let alpha = sinW / 2
                b0 = 1 + alpha * a
                b1 = -2 * cosW
                b2 = 1 - alpha * a
                a0 = 1 + alpha / a
                a1 = -2 * cosW
                a2 = 1 - alpha / a
            }
            coefficients += [b0 / a0, b1 / a0, b2 / a0, a1 / a0, a2 / a0]
        }
        eqSetup = coefficients.withUnsafeBufferPointer { vDSP_biquad_CreateSetup($0.baseAddress!, 5) }
        for i in delays.indices { delays[i] = [Float](repeating: 0, count: 2 * 5 + 2) }
    }
}

// MARK: - C callbacks (no captures allowed; the song's tap handle travels in the tap's storage)

private let tapInit: MTAudioProcessingTapInitCallback = { _, clientInfo, tapStorageOut in
    tapStorageOut.pointee = clientInfo
}

private let tapFinalize: MTAudioProcessingTapFinalizeCallback = { tap in
    Unmanaged<AudioTapHandle>.fromOpaque(MTAudioProcessingTapGetStorage(tap)).release()
}

private let tapPrepare: MTAudioProcessingTapPrepareCallback = { tap, _, format in
    let handle = Unmanaged<AudioTapHandle>.fromOpaque(MTAudioProcessingTapGetStorage(tap)).takeUnretainedValue()
    handle.sampleRate = format.pointee.mSampleRate
}

private let tapProcess: MTAudioProcessingTapProcessCallback = { tap, numberFrames, _, bufferListInOut, numberFramesOut, flagsOut in
    let status = MTAudioProcessingTapGetSourceAudio(tap, numberFrames, bufferListInOut, flagsOut, nil, numberFramesOut)
    guard status == noErr else { return }
    let handle = Unmanaged<AudioTapHandle>.fromOpaque(MTAudioProcessingTapGetStorage(tap)).takeUnretainedValue()
    handle.process(bufferListInOut, frames: Int(numberFramesOut.pointee))
}

// MARK: - Reverb

/// The classic Freeverb (Jezar at Dreampoint, public domain): eight damped comb filters
/// in parallel, then four all-pass filters in a row. `amount` goes from a small room to a big hall.
final class Freeverb {
    private static let combTuning = [1116, 1188, 1277, 1356, 1422, 1491, 1557, 1617]
    private static let allpassTuning = [556, 441, 341, 225]

    private struct Line {
        let buffer: UnsafeMutablePointer<Float>
        let length: Int
        var index = 0
        var store: Float = 0
    }

    private var combs: [Line] = []
    private var allpasses: [Line] = []
    private var input: UnsafeMutablePointer<Float>
    private var output: UnsafeMutablePointer<Float>
    private var capacity = 4096

    init(sampleRate: Double, spread: Bool) {
        let scale = sampleRate / 44_100
        let extra = spread ? 23 : 0
        func line(_ tuning: Int) -> Line {
            let length = max(1, Int(Double(tuning + extra) * scale))
            let buffer = UnsafeMutablePointer<Float>.allocate(capacity: length)
            buffer.initialize(repeating: 0, count: length)
            return Line(buffer: buffer, length: length)
        }
        combs = Self.combTuning.map { line($0) }
        allpasses = Self.allpassTuning.map { line($0) }
        input = .allocate(capacity: capacity)
        output = .allocate(capacity: capacity)
    }

    deinit {
        for l in combs { l.buffer.deallocate() }
        for l in allpasses { l.buffer.deallocate() }
        input.deallocate()
        output.deallocate()
    }

    func process(_ samples: UnsafeMutablePointer<Float>, frames: Int, stride: Int, amount: Float) {
        guard frames > 0 else { return }
        if frames > capacity {
            input.deallocate()
            output.deallocate()
            capacity = frames
            input = .allocate(capacity: capacity)
            output = .allocate(capacity: capacity)
        }
        let feedback: Float = 0.7 + 0.28 * (0.45 + 0.55 * amount)
        let damp: Float = 0.25
        let wet: Float = 0.9 * amount
        let dry: Float = 1 - 0.35 * amount

        for i in 0..<frames {
            input[i] = samples[i * stride] * 0.015
            output[i] = 0
        }
        for c in combs.indices {
            var l = combs[c]
            let buffer = l.buffer
            for i in 0..<frames {
                let y = buffer[l.index]
                l.store = y * (1 - damp) + l.store * damp
                buffer[l.index] = input[i] + l.store * feedback
                l.index += 1
                if l.index >= l.length { l.index = 0 }
                output[i] += y
            }
            combs[c] = l
        }
        for a in allpasses.indices {
            var l = allpasses[a]
            let buffer = l.buffer
            for i in 0..<frames {
                let held = buffer[l.index]
                let x = output[i]
                buffer[l.index] = x + held * 0.5
                output[i] = held - x
                l.index += 1
                if l.index >= l.length { l.index = 0 }
            }
            allpasses[a] = l
        }
        for i in 0..<frames {
            let j = i * stride
            samples[j] = samples[j] * dry + output[i] * wet
        }
    }
}