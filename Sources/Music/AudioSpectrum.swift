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
        guard CFAbsoluteTimeGetCurrent() - lastUpdate < 0.25 else { return nil }
        return bands
    }

    // MARK: - Attaching to a player item

    /// Builds an audio mix that routes `track` through the tap. Returns nil if the tap can't be created.
    func makeAudioMix(for track: AVAssetTrack) -> AVAudioMix? {
        var callbacks = MTAudioProcessingTapCallbacks(
            version: kMTAudioProcessingTapCallbacksVersion_0,
            clientInfo: UnsafeMutableRawPointer(Unmanaged.passUnretained(self).toOpaque()),
            init: tapInit,
            finalize: nil,
            prepare: tapPrepare,
            unprepare: nil,
            process: tapProcess
        )
        var tapRef: Unmanaged<MTAudioProcessingTap>?
        let status = MTAudioProcessingTapCreate(kCFAllocatorDefault, &callbacks, kMTAudioProcessingTapCreationFlag_PostEffects, &tapRef)
        // Create returns +1; the audio mix parameters keep their own reference.
        guard status == noErr, let tap = tapRef?.takeRetainedValue() else { return nil }

        let parameters = AVMutableAudioMixInputParameters(track: track)
        parameters.audioTapProcessor = tap
        let mix = AVMutableAudioMix()
        mix.inputParameters = [parameters]
        return mix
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

// MARK: - C callbacks (no captures allowed; the AudioSpectrum travels in the tap's storage)

private let tapInit: MTAudioProcessingTapInitCallback = { _, clientInfo, tapStorageOut in
    tapStorageOut.pointee = clientInfo
}

private let tapPrepare: MTAudioProcessingTapPrepareCallback = { tap, _, format in
    let spectrum = Unmanaged<AudioSpectrum>.fromOpaque(MTAudioProcessingTapGetStorage(tap)).takeUnretainedValue()
    spectrum.sampleRate = Float(format.pointee.mSampleRate)
}

private let tapProcess: MTAudioProcessingTapProcessCallback = { tap, numberFrames, _, bufferListInOut, numberFramesOut, flagsOut in
    let status = MTAudioProcessingTapGetSourceAudio(tap, numberFrames, bufferListInOut, flagsOut, nil, numberFramesOut)
    guard status == noErr else { return }

    let spectrum = Unmanaged<AudioSpectrum>.fromOpaque(MTAudioProcessingTapGetStorage(tap)).takeUnretainedValue()
    let buffers = UnsafeMutableAudioBufferListPointer(bufferListInOut)
    guard let first = buffers.first, let data = first.mData else { return }

    // Use the first channel. Non-interleaved: one channel per buffer. Interleaved: step over the others.
    let channels = max(1, Int(first.mNumberChannels))
    let available = Int(first.mDataByteSize) / MemoryLayout<Float>.size / channels
    let frames = min(Int(numberFramesOut.pointee), available)
    spectrum.analyze(data.assumingMemoryBound(to: Float.self), frames: frames, stride: channels)
}
