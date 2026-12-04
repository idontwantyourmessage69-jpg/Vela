import AVFoundation

/// Volume levelling: measures how loud a song is (once, in the background) and works out the
/// gain that brings it to a common level, so quiet and loud songs sit together.
enum Loudness {
    /// Level songs are nudged towards (average RMS, in dB below full scale).
    static let targetDB = -16.0

    /// Gain in dB for a local audio file, or nil if it can't be read.
    static func measureGainDB(_ url: URL) async -> Double? {
        let asset = AVURLAsset(url: url)
        guard let track = try? await asset.loadTracks(withMediaType: .audio).first,
              let reader = try? AVAssetReader(asset: asset) else { return nil }
        let output = AVAssetReaderTrackOutput(track: track, outputSettings: [
            AVFormatIDKey: kAudioFormatLinearPCM,
            AVLinearPCMBitDepthKey: 16,
            AVLinearPCMIsFloatKey: false,
            AVLinearPCMIsBigEndianKey: false,
            AVLinearPCMIsNonInterleaved: false,
        ])
        output.alwaysCopiesSampleData = false
        guard reader.canAdd(output) else { return nil }
        reader.add(output)
        guard reader.startReading() else { return nil }

        var sumSquares = 0.0
        var count = 0
        var scratch = [Int16]()
        while let sample = output.copyNextSampleBuffer() {
            guard let block = CMSampleBufferGetDataBuffer(sample) else { continue }
            let length = CMBlockBufferGetDataLength(block)
            let values = length / MemoryLayout<Int16>.size
            guard values > 0 else { continue }
            if scratch.count < values { scratch = [Int16](repeating: 0, count: values) }
            let copied = scratch.withUnsafeMutableBytes { raw in
                CMBlockBufferCopyDataBytes(block, atOffset: 0, dataLength: values * MemoryLayout<Int16>.size, destination: raw.baseAddress!)
            }
            guard copied == kCMBlockBufferNoErr else { continue }
            // Every 4th sample is plenty for an average.
            var i = 0
            while i < values {
                let v = Double(scratch[i]) / 32_768
                sumSquares += v * v
                count += 1
                i += 4
            }
        }
        guard count > 1000 else { return nil }
        let rms = sqrt(sumSquares / Double(count))
        guard rms > 0 else { return nil }
        let db = 20 * log10(rms)
        // Gentle limits: never more than ±9 dB.
        return max(-9, min(9, targetDB - db))
    }
}
