import Foundation

/// Lightweight, pure-Swift WAV (16kHz mono PCM16) audio conditioning:
/// - Computes energy/speech metrics (peakDb, rmsDb, speechRatio)
/// - Short-circuits pure silence so STT engines don't hallucinate on dead air
/// - Trims long leading/trailing silence while preserving safety padding
/// - Gently peak-normalizes quiet recordings up to -3 dBFS (capped at +18 dB gain)
public enum AudioPreprocessor {
    private static let silencePeakThresholdDb: Double = -46.0
    private static let targetPeakLinear: Double = 0.7079 // -3.0 dBFS
    private static let maxNormalizationGainDb: Double = 18.0
    private static let frameDurationMs: Int = 20
    private static let edgePaddingMs: Int = 160
    private static let minSpeechDurationMs: Int = 60

    public static func process(
        wavURL: URL,
        trimSilence: Bool = true,
        normalizeAudio: Bool = true,
        deviceName: String? = nil
    ) -> AudioMetrics {
        guard let wav = readPCM16MonoWAV(from: wavURL),
              wav.sampleRate > 0,
              !wav.samples.isEmpty
        else {
            return AudioMetrics(
                rawDurationMs: 0,
                trimmedDurationMs: 0,
                peakDb: -96.0,
                rmsDb: -96.0,
                speechRatio: 0.0,
                gainAppliedDb: 0.0,
                isLikelySilence: true,
                deviceName: deviceName
            )
        }

        let sampleRate = wav.sampleRate
        var samples = wav.samples
        let rawCount = samples.count
        let rawDurationMs = Int(Double(rawCount) / Double(sampleRate) * 1000.0)

        let rawStats = computeStats(samples: samples)
        let frameSize = max(1, sampleRate * frameDurationMs / 1000)
        let frameCount = max(1, (rawCount + frameSize - 1) / frameSize)

        var frameRMS = [Double](repeating: 0, count: frameCount)
        for f in 0..<frameCount {
            let start = f * frameSize
            let end = min(rawCount, start + frameSize)
            guard end > start else { continue }
            var sumSq: Double = 0
            for i in start..<end {
                let s = Double(samples[i]) / 32768.0
                sumSq += s * s
            }
            frameRMS[f] = sqrt(sumSq / Double(end - start))
        }

        // Estimate noise floor from lower 20th percentile of frame RMS
        let sortedRMS = frameRMS.sorted()
        let noiseFloor = sortedRMS[min(sortedRMS.count - 1, max(0, sortedRMS.count / 5))]
        // Adaptive voice activity threshold: above absolute floor (-44 dBFS ~ 0.0063) and 2.5x noise floor
        let speechThreshold = max(0.0063, min(0.045, noiseFloor * 2.5 + 0.0025))

        var firstSpeechFrame: Int?
        var lastSpeechFrame: Int?
        var speechFrames = 0
        for (idx, rms) in frameRMS.enumerated() {
            if rms >= speechThreshold {
                if firstSpeechFrame == nil { firstSpeechFrame = idx }
                lastSpeechFrame = idx
                speechFrames += 1
            }
        }

        let speechRatio = Double(speechFrames) / Double(frameCount)
        let activeSpeechMs = speechFrames * frameDurationMs
        let isLikelySilence =
            rawStats.peakDb < silencePeakThresholdDb ||
            activeSpeechMs < minSpeechDurationMs

        if isLikelySilence {
            return AudioMetrics(
                rawDurationMs: rawDurationMs,
                trimmedDurationMs: rawDurationMs,
                peakDb: round1(rawStats.peakDb),
                rmsDb: round1(rawStats.rmsDb),
                speechRatio: round2(speechRatio),
                gainAppliedDb: 0.0,
                isLikelySilence: true,
                deviceName: deviceName
            )
        }

        var didModify = false

        // 1. Trim leading/trailing silence with generous safety padding
        if trimSilence, let first = firstSpeechFrame, let last = lastSpeechFrame {
            let padFrames = max(1, edgePaddingMs / frameDurationMs)
            let startSample = max(0, (first - padFrames) * frameSize)
            let endSample = min(rawCount, (last + padFrames + 1) * frameSize)
            if endSample > startSample && (startSample > 0 || endSample < rawCount) {
                // Only rewrite if we actually trim at least 120ms of dead air
                let trimmedSamples = rawCount - (endSample - startSample)
                if trimmedSamples >= sampleRate * 120 / 1000 {
                    samples = Array(samples[startSample..<endSample])
                    didModify = true
                }
            }
        }

        // 2. Gentle peak normalization (boost quiet microphones without clipping)
        var gainAppliedDb: Double = 0.0
        if normalizeAudio {
            let currentPeak = maxAbsNormalized(samples: samples)
            if currentPeak > 1e-4 && currentPeak < targetPeakLinear * 0.85 {
                let maxGainLinear = pow(10.0, maxNormalizationGainDb / 20.0)
                let gain = min(targetPeakLinear / currentPeak, maxGainLinear)
                if gain > 1.12 {
                    for i in 0..<samples.count {
                        let scaled = Double(samples[i]) * gain
                        let clamped = max(-32767.0, min(32767.0, scaled))
                        samples[i] = Int16(clamped.rounded())
                    }
                    gainAppliedDb = 20.0 * log10(gain)
                    didModify = true
                }
            }
        }

        let trimmedDurationMs = Int(Double(samples.count) / Double(sampleRate) * 1000.0)
        if didModify {
            try? writePCM16MonoWAV(samples: samples, sampleRate: sampleRate, to: wavURL)
        }

        let finalStats = didModify ? computeStats(samples: samples) : rawStats
        return AudioMetrics(
            rawDurationMs: rawDurationMs,
            trimmedDurationMs: trimmedDurationMs,
            peakDb: round1(finalStats.peakDb),
            rmsDb: round1(finalStats.rmsDb),
            speechRatio: round2(speechRatio),
            gainAppliedDb: round1(gainAppliedDb),
            isLikelySilence: false,
            deviceName: deviceName
        )
    }

    // MARK: - Canonical PCM16 Mono WAV I/O

    public struct WAVBuffer {
        public let sampleRate: Int
        public let samples: [Int16]
    }

    public static func readPCM16MonoWAV(from url: URL) -> WAVBuffer? {
        guard let data = try? Data(contentsOf: url), data.count >= 44 else { return nil }
        guard String(data: data[0..<4], encoding: .ascii) == "RIFF",
              String(data: data[8..<12], encoding: .ascii) == "WAVE"
        else {
            return nil
        }

        var offset = 12
        var sampleRate = 16_000
        var channels = 1
        var bitsPerSample = 16
        var audioFormat = 1
        var pcmRange: Range<Int>?

        while offset + 8 <= data.count {
            let chunkID = String(data: data[offset..<(offset + 4)], encoding: .ascii) ?? ""
            let chunkSize = Int(readUInt32LE(data, at: offset + 4))
            let chunkStart = offset + 8
            let chunkEnd = min(data.count, chunkStart + chunkSize)

            if chunkID == "fmt " && chunkSize >= 16 && chunkStart + 16 <= data.count {
                audioFormat = Int(readUInt16LE(data, at: chunkStart))
                channels = Int(readUInt16LE(data, at: chunkStart + 2))
                sampleRate = Int(readUInt32LE(data, at: chunkStart + 4))
                bitsPerSample = Int(readUInt16LE(data, at: chunkStart + 14))
            } else if chunkID == "data" {
                pcmRange = chunkStart..<chunkEnd
                break
            }

            // Chunks are word-aligned (even byte boundary)
            let paddedSize = chunkSize + (chunkSize % 2)
            offset = chunkStart + paddedSize
        }

        guard audioFormat == 1, channels == 1, bitsPerSample == 16, let range = pcmRange else {
            return nil
        }

        let sampleCount = (range.upperBound - range.lowerBound) / 2
        guard sampleCount > 0 else { return nil }

        var samples = [Int16](repeating: 0, count: sampleCount)
        data.withUnsafeBytes { raw in
            guard let base = raw.baseAddress else { return }
            let src = base.advanced(by: range.lowerBound).assumingMemoryBound(to: Int16.self)
            for i in 0..<sampleCount {
                samples[i] = Int16(littleEndian: src[i])
            }
        }
        return WAVBuffer(sampleRate: sampleRate, samples: samples)
    }

    public static func writePCM16MonoWAV(samples: [Int16], sampleRate: Int, to url: URL) throws {
        let numChannels: UInt16 = 1
        let bitsPerSample: UInt16 = 16
        let byteRate = UInt32(sampleRate) * UInt32(numChannels) * UInt32(bitsPerSample / 8)
        let blockAlign = numChannels * (bitsPerSample / 8)
        let dataSize = UInt32(samples.count * 2)
        let riffSize = UInt32(36) + dataSize

        var out = Data(capacity: 44 + Int(dataSize))
        out.append("RIFF".data(using: .ascii)!)
        appendUInt32LE(&out, riffSize)
        out.append("WAVE".data(using: .ascii)!)
        out.append("fmt ".data(using: .ascii)!)
        appendUInt32LE(&out, 16)
        appendUInt16LE(&out, 1) // PCM
        appendUInt16LE(&out, numChannels)
        appendUInt32LE(&out, UInt32(sampleRate))
        appendUInt32LE(&out, byteRate)
        appendUInt16LE(&out, blockAlign)
        appendUInt16LE(&out, bitsPerSample)
        out.append("data".data(using: .ascii)!)
        appendUInt32LE(&out, dataSize)

        let leSamples = samples.map { $0.littleEndian }
        leSamples.withUnsafeBytes { bytes in
            out.append(contentsOf: bytes)
        }
        try out.write(to: url, options: .atomic)
    }

    // MARK: - Math Helpers

    private static func maxAbsNormalized(samples: [Int16]) -> Double {
        var peak: Int32 = 0
        for s in samples {
            let a = abs(Int32(s))
            if a > peak { peak = a }
        }
        return Double(peak) / 32768.0
    }

    private static func computeStats(samples: [Int16]) -> (peakDb: Double, rmsDb: Double) {
        guard !samples.isEmpty else { return (-96.0, -96.0) }
        var peak: Int32 = 0
        var sumSq: Double = 0
        for s in samples {
            let v = Int32(s)
            let a = abs(v)
            if a > peak { peak = a }
            let f = Double(v) / 32768.0
            sumSq += f * f
        }
        let peakLinear = Double(peak) / 32768.0
        let rmsLinear = sqrt(sumSq / Double(samples.count))
        let peakDb = 20.0 * log10(max(peakLinear, 1e-5))
        let rmsDb = 20.0 * log10(max(rmsLinear, 1e-5))
        return (peakDb, rmsDb)
    }

    private static func readUInt16LE(_ data: Data, at offset: Int) -> UInt16 {
        UInt16(data[offset]) | (UInt16(data[offset + 1]) << 8)
    }

    private static func readUInt32LE(_ data: Data, at offset: Int) -> UInt32 {
        UInt32(data[offset])
            | (UInt32(data[offset + 1]) << 8)
            | (UInt32(data[offset + 2]) << 16)
            | (UInt32(data[offset + 3]) << 24)
    }

    private static func appendUInt16LE(_ data: inout Data, _ value: UInt16) {
        var le = value.littleEndian
        withUnsafeBytes(of: &le) { data.append(contentsOf: $0) }
    }

    private static func appendUInt32LE(_ data: inout Data, _ value: UInt32) {
        var le = value.littleEndian
        withUnsafeBytes(of: &le) { data.append(contentsOf: $0) }
    }

    private static func round1(_ v: Double) -> Double { (v * 10).rounded() / 10 }
    private static func round2(_ v: Double) -> Double { (v * 100).rounded() / 100 }
}
