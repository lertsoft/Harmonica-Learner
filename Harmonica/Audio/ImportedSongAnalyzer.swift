import AVFoundation
import Accelerate
import Foundation

nonisolated struct ImportedSongAnalysis {
    let notes: [HarmonicaNoteEvent]
    let duration: TimeInterval
    let arrangement: HarmonicaArrangementSummary
}

nonisolated enum ImportedSongAnalyzerError: LocalizedError, Equatable {
    case unreadableAudio
    case cancelled

    var errorDescription: String? {
        switch self {
        case .unreadableAudio: return "The selected audio file could not be read."
        case .cancelled: return "Song analysis was cancelled."
        }
    }
}

/// Best-effort multipitch estimation, followed by a playable single-hole arrangement.
/// Spectral evidence is approximate in mixed recordings; no generic melody is substituted.
nonisolated struct ImportedSongAnalyzer {
    private struct FFTScratch {
        var samples: [Float]
        var real: [Float]
        var imaginary: [Float]
        var power: [Float]
        var magnitudes: [Double]

        init(size: Int) {
            self.samples = [Float](repeating: 0, count: size)
            self.real = [Float](repeating: 0, count: size / 2)
            self.imaginary = [Float](repeating: 0, count: size / 2)
            self.power = [Float](repeating: 0, count: size / 2)
            self.magnitudes = [Double](repeating: 0, count: size / 2)
        }
    }

    func analyze(
        url: URL,
        layout: HarmonicaLayout,
        progress: ((Double) -> Void)? = nil,
        shouldCancel: () -> Bool = { false }
    ) throws -> ImportedSongAnalysis {
        let file = try AVAudioFile(forReading: url)
        let sampleRate = file.processingFormat.sampleRate
        guard sampleRate.isFinite, sampleRate > 0 else {
            throw ImportedSongAnalyzerError.unreadableAudio
        }
        let estimatedLength = max(1, file.length)
        // ~186 ms overlapping windows at every supported file sample rate. No time cap.
        let log2Size = vDSP_Length(max(9, min(16, Int(ceil(log2(sampleRate * 0.15))))))
        let size = 1 << Int(log2Size)
        let hop = size / 4
        guard let fft = vDSP_create_fftsetup(log2Size, FFTRadix(kFFTRadix2)) else {
            throw ImportedSongAnalyzerError.unreadableAudio
        }
        defer { vDSP_destroy_fftsetup(fft) }

        let channelCount = Int(file.processingFormat.channelCount)
        guard channelCount > 0,
              let readBuffer = AVAudioPCMBuffer(
                pcmFormat: file.processingFormat,
                frameCapacity: AVAudioFrameCount(size)
              ) else {
            throw ImportedSongAnalyzerError.unreadableAudio
        }

        var channelSamples = [[Float]](repeating: [], count: channelCount)
        var readOffset = 0
        var eofReached = false
        var totalFramesRead: AVAudioFramePosition = 0

        var window = [Float](repeating: 0, count: size)
        vDSP_hann_window(&window, vDSP_Length(size), Int32(vDSP_HANN_NORM))
        var scratch = FFTScratch(size: size)

        var observations: [PitchObservation] = []
        var position: AVAudioFramePosition = 0
        var previousHopRMS = 0.0
        progress?(0)

        while true {
            guard !shouldCancel() else { throw ImportedSongAnalyzerError.cancelled }

            let currentAvailable = (channelSamples.first?.count ?? 0) - readOffset
            let needed = size - currentAvailable
            if needed > 0 && !eofReached {
                readBuffer.frameLength = 0
                do {
                    try file.read(into: readBuffer, frameCount: AVAudioFrameCount(needed))
                    let framesRead = Int(readBuffer.frameLength)
                    if framesRead == 0 {
                        eofReached = true
                    } else if let channels = readBuffer.floatChannelData {
                        for channel in 0..<channelCount {
                            channelSamples[channel].append(
                                contentsOf: UnsafeBufferPointer(start: channels[channel], count: framesRead)
                            )
                        }
                        totalFramesRead += AVAudioFramePosition(framesRead)
                        if framesRead < needed {
                            eofReached = true
                        }
                    } else {
                        throw ImportedSongAnalyzerError.unreadableAudio
                    }
                } catch let error as ImportedSongAnalyzerError {
                    throw error
                } catch {
                    if totalFramesRead > 0 {
                        eofReached = true
                    } else {
                        throw error
                    }
                }
            }

            let available = (channelSamples.first?.count ?? 0) - readOffset
            guard available > 0 else { break }
            let windowCount = min(size, available)

            let frequencies = try pitches(
                channels: channelSamples,
                offset: readOffset,
                windowCount: windowCount,
                sampleRate: sampleRate,
                size: size,
                window: window,
                fft: fft,
                log2Size: log2Size,
                scratch: &scratch,
                shouldCancel: shouldCancel
            )

            let consumed = min(hop, available)
            var hopRMS = 0.0
            for channel in channelSamples {
                var sumSq = 0.0
                for idx in readOffset..<(readOffset + consumed) {
                    let s = Double(channel[idx])
                    sumSq += s * s
                }
                hopRMS = max(hopRMS, sqrt(sumSq / Double(max(1, consumed))))
            }
            let newAttack = previousHopRMS > 0.003 && hopRMS > previousHopRMS * 1.8
            observations.append(PitchObservation(
                frequencies: frequencies, duration: Double(consumed) / sampleRate, startsNewNote: newAttack
            ))
            previousHopRMS = hopRMS
            position += AVAudioFramePosition(consumed)
            readOffset += consumed

            if readOffset >= size * 4 {
                for channel in 0..<channelCount {
                    channelSamples[channel].removeFirst(readOffset)
                }
                readOffset = 0
            }

            progress?(min(0.99, Double(position) / Double(estimatedLength)))
        }

        guard !shouldCancel() else { throw ImportedSongAnalyzerError.cancelled }
        guard totalFramesRead > 0 else { throw ImportedSongAnalyzerError.unreadableAudio }
        let duration = Double(totalFramesRead) / sampleRate
        let arrangement = HarmonicaArrangement.make(from: observations, layout: layout)
        guard !shouldCancel() else { throw ImportedSongAnalyzerError.cancelled }
        progress?(1)
        return ImportedSongAnalysis(notes: arrangement.notes, duration: duration, arrangement: arrangement.summary)
    }

    static func makeSuggestedEvents(from observations: [PitchObservation], layout: HarmonicaLayout) -> [HarmonicaNoteEvent] {
        HarmonicaArrangement.make(from: observations, layout: layout).notes
    }

    private func pitches(
        channels: [[Float]],
        offset: Int,
        windowCount: Int,
        sampleRate: Double,
        size: Int,
        window: [Float],
        fft: FFTSetup,
        log2Size: vDSP_Length,
        scratch: inout FFTScratch,
        shouldCancel: () -> Bool
    ) throws -> [Double] {
        guard windowCount > 0 else { return [] }
        for index in 0..<(size / 2) {
            scratch.power[index] = 0
        }
        var rms: Double = 0

        // Add channel energies rather than samples: stereo phase cancellation cannot erase a note.
        for channel in channels {
            guard !shouldCancel() else { throw ImportedSongAnalyzerError.cancelled }
            guard offset + windowCount <= channel.count else { continue }

            var sum: Float = 0
            for i in 0..<windowCount {
                sum += channel[offset + i]
            }
            let mean = sum / Float(windowCount)

            var energy = 0.0
            for i in 0..<windowCount {
                let value = channel[offset + i] - mean
                energy += Double(value * value)
                scratch.samples[i] = value * window[i]
            }
            if windowCount < size {
                for i in windowCount..<size {
                    scratch.samples[i] = 0
                }
            }
            rms = max(rms, sqrt(energy / Double(windowCount)))

            scratch.real.withUnsafeMutableBufferPointer { re in
                scratch.imaginary.withUnsafeMutableBufferPointer { im in
                    var split = DSPSplitComplex(realp: re.baseAddress!, imagp: im.baseAddress!)
                    scratch.samples.withUnsafeBufferPointer { input in
                        input.baseAddress!.withMemoryRebound(to: DSPComplex.self, capacity: size / 2) {
                            vDSP_ctoz($0, 2, &split, 1, vDSP_Length(size / 2))
                        }
                    }
                    vDSP_fft_zrip(fft, &split, 1, log2Size, FFTDirection(FFT_FORWARD))
                    // DC and Nyquist are packed together; neither is a note candidate.
                    for index in 1..<(size / 2) {
                        scratch.power[index] += re[index] * re[index] + im[index] * im[index]
                    }
                }
            }
        }

        guard rms >= 0.003 else { return [] }
        for index in 0..<(size / 2) {
            scratch.magnitudes[index] = sqrt(Double(scratch.power[index]))
        }
        let lower = max(2, Int(80 * Double(size) / sampleRate))
        let upper = min(size / 2 - 2, Int(2_200 * Double(size) / sampleRate))
        guard lower < upper else { return [] }
        let band = scratch.magnitudes[lower...upper]
        let noise = band.sorted()[(upper - lower) / 2]
        let strongest = band.max() ?? 0
        guard strongest > max(0.01, noise * 12) else { return [] }

        struct Peak {
            let frequency: Double
            let amplitude: Double
        }
        var peaks: [Peak] = []
        let threshold = max(noise * 10, strongest * 0.16)
        for bin in lower...upper {
            let amplitude = scratch.magnitudes[bin]
            guard amplitude > threshold,
                  amplitude > scratch.magnitudes[bin - 1],
                  amplitude >= scratch.magnitudes[bin + 1] else { continue }
            // Parabolic interpolation avoids quantizing a pitch to the nearest FFT bin.
            let left = log(max(1e-12, scratch.magnitudes[bin - 1]))
            let middle = log(max(1e-12, amplitude))
            let right = log(max(1e-12, scratch.magnitudes[bin + 1]))
            let denominator = left - 2 * middle + right
            let delta = abs(denominator) > 1e-12 ? 0.5 * (left - right) / denominator : 0
            let frequency = (Double(bin) + max(-0.5, min(0.5, delta))) * sampleRate / Double(size)
            guard let pitch = NoteMapper.pitch(for: frequency), abs(pitch.centsOffset) < 40 else { continue }
            peaks.append(Peak(frequency: frequency, amplitude: amplitude))
        }

        func isHarmonic(_ higher: Double, of lower: Double) -> Bool {
            let multiple = (higher / lower).rounded()
            return multiple >= 2 && multiple <= 8 && abs(1200 * log2(higher / (lower * multiple))) < 45
        }

        var detected: [Double] = []
        while !peaks.isEmpty, detected.count < 4 {
            guard !shouldCancel() else { throw ImportedSongAnalyzerError.cancelled }
            var bestIndex = 0
            var bestScore = -Double.infinity
            for i in peaks.indices {
                let candidate = peaks[i]
                var score = candidate.amplitude
                for other in peaks where isHarmonic(other.frequency, of: candidate.frequency) {
                    score += other.amplitude * 0.7
                }
                if score > bestScore {
                    bestScore = score
                    bestIndex = i
                }
            }
            let best = peaks[bestIndex]
            detected.append(best.frequency)
            peaks.removeAll { abs(1200 * log2($0.frequency / best.frequency)) < 50 || isHarmonic($0.frequency, of: best.frequency) }
        }
        return detected.sorted()
    }
}

nonisolated struct PitchObservation {
    let frequencies: [Double]
    let duration: TimeInterval

    let startsNewNote: Bool

    init(frequencies: [Double], duration: TimeInterval, startsNewNote: Bool = false) {
        self.frequencies = frequencies
        self.duration = duration
        self.startsNewNote = startsNewNote
    }

    init(frequency: Double?, duration: TimeInterval) {
        self.init(frequencies: frequency.map { [$0] } ?? [], duration: duration)
    }
}
