import AVFoundation
import Combine
import Foundation

enum NotePlaybackServiceError: LocalizedError {
    case invalidNote
    case noPlayableNotes
    case unableToCreateBuffer
    case unableToStartPlayback

    var errorDescription: String? {
        switch self {
        case .invalidNote:
            return "This note cannot be previewed."
        case .noPlayableNotes:
            return "This song does not contain any playable notes."
        case .unableToCreateBuffer:
            return "A reference tone could not be created."
        case .unableToStartPlayback:
            return "Audio output could not be started."
        }
    }
}

nonisolated private final class SendablePCMBuffer: @unchecked Sendable {
    let buffer: AVAudioPCMBuffer

    init(_ buffer: AVAudioPCMBuffer) {
        self.buffer = buffer
    }
}

@MainActor
final class NotePlaybackService: ObservableObject {
    @Published private(set) var isPlaying = false
    @Published private(set) var isPlayingReferenceNote = false
    @Published private(set) var isPlayingSequence = false

    private let engine = AVAudioEngine()
    private let player = AVAudioPlayerNode()
    private let sampleRate = 44_100.0
    private let synthesisQueue = DispatchQueue(
        label: "com.kosukobo.Harmonica.note-synthesis",
        qos: .userInitiated
    )
    private var playbackID = UUID()
    private var sequenceTones: [(frequency: Double, duration: TimeInterval)] = []
    private var sequenceToneIndex = 0
    private var sequenceFrameOffset = 0
    private var sequenceBuffersInFlight = 0
    private var isSynthesizingSequenceBuffer = false
    private var cancellables = Set<AnyCancellable>()

    init() {
        engine.attach(player)
        let format = AVAudioFormat(standardFormatWithSampleRate: sampleRate, channels: 1)
        engine.connect(player, to: engine.mainMixerNode, format: format)
        registerLifecycleObservers()
    }

    nonisolated deinit {}

    @MainActor
    func play(noteName: String, duration: TimeInterval = 0.8) async throws {
        guard let frequency = NoteMapper.frequency(for: noteName) else {
            throw NotePlaybackServiceError.invalidNote
        }

        stop()
        let currentPlaybackID = playbackID
        let rate = sampleRate
        let bufferBox: SendablePCMBuffer? = await withCheckedContinuation { continuation in
            synthesisQueue.async {
                guard let buffer = Self.makeSingleBuffer(frequency: frequency, duration: duration, sampleRate: rate) else {
                    continuation.resume(returning: nil)
                    return
                }
                continuation.resume(returning: SendablePCMBuffer(buffer))
            }
        }
        guard playbackID == currentPlaybackID, !Task.isCancelled else { return }
        guard let buffer = bufferBox?.buffer else {
            throw NotePlaybackServiceError.unableToCreateBuffer
        }

        try await startPlayback(buffer: buffer, playbackID: currentPlaybackID)
    }

    /// Plays only newly synthesized tones. The imported source recording is not mixed into this cover.
    @MainActor
    func play(events: [HarmonicaNoteEvent]) async throws {
        let tones = Self.coverTones(for: events)
        guard !tones.isEmpty else { throw NotePlaybackServiceError.noPlayableNotes }
        stop()
        let currentPlaybackID = playbackID
        try await AppAudioSession.activate()
        guard playbackID == currentPlaybackID, !Task.isCancelled else { return }

        sequenceTones = tones
        sequenceToneIndex = 0
        sequenceFrameOffset = 0
        sequenceBuffersInFlight = 0

        let rate = sampleRate
        // Synthesize the initial 3 half-second buffers off the main actor.
        let prefillResult: (boxes: [SendablePCMBuffer], toneIndex: Int, frameOffset: Int) =
            await withCheckedContinuation { continuation in
                synthesisQueue.async {
                    var boxes: [SendablePCMBuffer] = []
                    var tIndex = 0
                    var fOffset = 0
                    for _ in 0..<3 {
                        guard let chunk = Self.makeSequenceBuffer(
                            tones: tones,
                            toneIndex: tIndex,
                            frameOffset: fOffset,
                            sampleRate: rate
                        ) else { break }
                        boxes.append(SendablePCMBuffer(chunk.buffer))
                        tIndex = chunk.nextToneIndex
                        fOffset = chunk.nextFrameOffset
                    }
                    continuation.resume(returning: (boxes, tIndex, fOffset))
                }
            }

        guard playbackID == currentPlaybackID else { return }
        guard !Task.isCancelled else {
            stop()
            return
        }
        let initialBoxes = prefillResult.boxes

        guard !initialBoxes.isEmpty else { throw NotePlaybackServiceError.unableToCreateBuffer }

        sequenceToneIndex = prefillResult.toneIndex
        sequenceFrameOffset = prefillResult.frameOffset

        engine.prepare()
        do {
            if !engine.isRunning { try engine.start() }
        } catch {
            stop()
            throw error
        }

        isPlaying = true
        isPlayingReferenceNote = false
        isPlayingSequence = true

        for box in initialBoxes {
            scheduleSequenceBuffer(box.buffer, playbackID: currentPlaybackID)
        }

        player.play()
        guard player.isPlaying else {
            stop()
            throw NotePlaybackServiceError.unableToStartPlayback
        }
    }

    /// A zero-frequency segment is a rest. Source timestamps retain gaps; very fast
    /// arpeggios expand the playable timeline rather than dropping their chord tones.
    nonisolated static func coverTones(for events: [HarmonicaNoteEvent]) -> [(frequency: Double, duration: TimeInterval)] {
        var tones: [(frequency: Double, duration: TimeInterval)] = []
        var sourceCursor = 0.0
        for event in events {
            guard event.duration.isFinite, event.duration > 0,
                  let frequency = NoteMapper.frequency(for: event.note) else { continue }
            if let start = event.startTime, start.isFinite, start > sourceCursor {
                tones.append((0, start - sourceCursor))
            }
            tones.append((frequency, event.duration))
            let sourceDuration = event.sourceDuration.flatMap { $0.isFinite && $0 > 0 ? $0 : nil } ?? event.duration
            sourceCursor = max(sourceCursor, event.startTime ?? sourceCursor) + sourceDuration
        }
        return tones
    }

    @MainActor
    private func produceAndScheduleNextSequenceBuffer(playbackID currentPlaybackID: UUID) {
        guard playbackID == currentPlaybackID, !isSynthesizingSequenceBuffer else { return }
        guard sequenceBuffersInFlight < 3 else { return }
        guard sequenceToneIndex < sequenceTones.count else {
            finishSequenceIfIdle(playbackID: currentPlaybackID)
            return
        }

        let tones = sequenceTones
        let tIndex = sequenceToneIndex
        let fOffset = sequenceFrameOffset
        let rate = sampleRate

        // A single synthesis job owns the cursor until its result is scheduled.
        isSynthesizingSequenceBuffer = true
        synthesisQueue.async { [weak self] in
            let chunk = Self.makeSequenceBuffer(
                tones: tones,
                toneIndex: tIndex,
                frameOffset: fOffset,
                sampleRate: rate
            )
            let box = chunk.map { SendablePCMBuffer($0.buffer) }
            let nextTone = chunk?.nextToneIndex ?? tones.count
            let nextOffset = chunk?.nextFrameOffset ?? 0
            Task { @MainActor [weak self] in
                guard let self, self.playbackID == currentPlaybackID else { return }
                self.isSynthesizingSequenceBuffer = false
                self.sequenceToneIndex = nextTone
                self.sequenceFrameOffset = nextOffset
                if let box {
                    self.scheduleSequenceBuffer(box.buffer, playbackID: currentPlaybackID)
                }
                self.produceAndScheduleNextSequenceBuffer(playbackID: currentPlaybackID)
            }
        }
    }

    @MainActor
    private func scheduleSequenceBuffer(_ buffer: AVAudioPCMBuffer, playbackID currentPlaybackID: UUID) {
        guard playbackID == currentPlaybackID else { return }
        sequenceBuffersInFlight += 1
        player.scheduleBuffer(buffer, completionCallbackType: .dataPlayedBack) { [weak self] _ in
            Task { @MainActor [weak self] in
                guard let self, self.playbackID == currentPlaybackID else { return }
                self.sequenceBuffersInFlight -= 1
                self.produceAndScheduleNextSequenceBuffer(playbackID: currentPlaybackID)
            }
        }
    }

    @MainActor
    private func finishSequenceIfIdle(playbackID currentPlaybackID: UUID) {
        guard playbackID == currentPlaybackID,
              !isSynthesizingSequenceBuffer, sequenceBuffersInFlight == 0 else { return }
        stop()
    }

    nonisolated private static func makeSequenceBuffer(
        tones: [(frequency: Double, duration: TimeInterval)],
        toneIndex: Int,
        frameOffset: Int,
        sampleRate: Double
    ) -> (buffer: AVAudioPCMBuffer, nextToneIndex: Int, nextFrameOffset: Int)? {
        var currentToneIndex = toneIndex
        var currentFrameOffset = frameOffset
        guard currentToneIndex < tones.count,
              let format = AVAudioFormat(standardFormatWithSampleRate: sampleRate, channels: 1),
              let buffer = AVAudioPCMBuffer(pcmFormat: format, frameCapacity: AVAudioFrameCount(sampleRate / 2)),
              let samples = buffer.floatChannelData?[0] else { return nil }

        var written = 0
        let capacity = Int(buffer.frameCapacity)
        while written < capacity, currentToneIndex < tones.count {
            let tone = tones[currentToneIndex]
            let toneFrames = max(1, Int(min(tone.duration, Double(Int.max / 2) / sampleRate) * sampleRate))
            let count = min(capacity - written, toneFrames - currentFrameOffset)
            for frame in 0..<count {
                let offset = currentFrameOffset + frame
                let time = Double(offset) / sampleRate
                let attack = min(1, time / 0.008)
                let release = min(1, Double(toneFrames - offset - 1) / sampleRate / 0.015)
                samples[written + frame] = tone.frequency == 0 ? 0 : Float(
                    (sin(2 * .pi * tone.frequency * time)
                     + 0.24 * sin(2 * .pi * tone.frequency * 2 * time + 0.08)
                     + 0.09 * sin(2 * .pi * tone.frequency * 3 * time + 0.17))
                    * attack * release * (0.96 + 0.04 * sin(2 * .pi * 5.2 * time)) * 0.19
                )
            }
            written += count
            currentFrameOffset += count
            if currentFrameOffset >= toneFrames {
                currentToneIndex += 1
                currentFrameOffset = 0
            }
        }
        guard written > 0 else { return nil }
        buffer.frameLength = AVAudioFrameCount(written)
        return (buffer, currentToneIndex, currentFrameOffset)
    }

    nonisolated private static func makeSingleBuffer(
        frequency: Double,
        duration: TimeInterval,
        sampleRate: Double
    ) -> AVAudioPCMBuffer? {
        let clampedDuration = min(2, max(0.25, duration))
        let totalFrames = Int(sampleRate * clampedDuration)
        guard totalFrames > 0,
              totalFrames <= Int(sampleRate * 240),
              let format = AVAudioFormat(standardFormatWithSampleRate: sampleRate, channels: 1),
              let buffer = AVAudioPCMBuffer(
                pcmFormat: format,
                frameCapacity: AVAudioFrameCount(totalFrames)
              ),
              let samples = buffer.floatChannelData?[0] else { return nil }

        buffer.frameLength = AVAudioFrameCount(totalFrames)
        for frame in 0..<totalFrames {
            let time = Double(frame) / sampleRate
            let progress = Double(frame) / Double(max(1, totalFrames - 1))
            let attack = min(1, progress / 0.035)
            let release = min(1, (1 - progress) / 0.09)
            let breathPulse = 0.96 + 0.04 * sin(2 * .pi * 5.2 * time)
            let fundamental = sin(2 * .pi * frequency * time)
            let secondHarmonic = 0.24 * sin(2 * .pi * frequency * 2 * time + 0.08)
            let thirdHarmonic = 0.09 * sin(2 * .pi * frequency * 3 * time + 0.17)
            samples[frame] = Float(
                (fundamental + secondHarmonic + thirdHarmonic) * attack * release * breathPulse * 0.19
            )
        }

        return buffer
    }

    @MainActor
    private func startPlayback(buffer: AVAudioPCMBuffer, playbackID currentPlaybackID: UUID) async throws {
        try await AppAudioSession.activate()
        guard playbackID == currentPlaybackID, !Task.isCancelled else { return }

        engine.prepare()
        if !engine.isRunning {
            do {
                try engine.start()
            } catch {
                player.stop()
                playbackID = UUID()
                throw error
            }
        }

        schedule(buffer, playbackID: currentPlaybackID)
        isPlaying = true
        isPlayingReferenceNote = true
        player.play()
        guard player.isPlaying else {
            stop()
            throw NotePlaybackServiceError.unableToStartPlayback
        }
    }

    private func schedule(_ buffer: AVAudioPCMBuffer, playbackID currentPlaybackID: UUID) {
        player.scheduleBuffer(buffer, completionCallbackType: .dataPlayedBack) { [weak self] _ in
            Task { @MainActor [weak self] in
                guard let self, self.playbackID == currentPlaybackID else { return }
                self.stop()
            }
        }
    }

    func stop() {
        playbackID = UUID()
        player.stop()
        if engine.isRunning {
            engine.stop()
        }
        sequenceTones = []
        sequenceToneIndex = 0
        sequenceFrameOffset = 0
        sequenceBuffersInFlight = 0
        isSynthesizingSequenceBuffer = false
        isPlaying = false
        isPlayingReferenceNote = false
        isPlayingSequence = false
    }

    private func registerLifecycleObservers() {
        let center = NotificationCenter.default
        center.publisher(for: AVAudioSession.interruptionNotification)
            .receive(on: DispatchQueue.main)
            .sink { [weak self] notification in
                let rawType = notification.userInfo?[AVAudioSessionInterruptionTypeKey] as? UInt
                guard let rawType,
                      let type = AVAudioSession.InterruptionType(rawValue: rawType),
                      type == .began else { return }
                self?.stop()
            }
            .store(in: &cancellables)

        center.publisher(for: .AVAudioEngineConfigurationChange, object: engine)
            .receive(on: DispatchQueue.main)
            .sink { [weak self] _ in
                self?.stop()
            }
            .store(in: &cancellables)
    }
}
