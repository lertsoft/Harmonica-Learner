import AVFoundation
import AudioKit
import AudioKitEX
import Combine
import SoundpipeAudioKit

enum AudioEngineServiceError: LocalizedError {
    case noInputNode
    case unableToStartFreestyleRecording
    case unableToStartSongRecording
    case freestyleAudioFileMissing
    case unableToStartFreestylePlayback

    var errorDescription: String? {
        switch self {
        case .noInputNode:
            return "No microphone input is available."
        case .unableToStartFreestyleRecording:
            return "Could not start freestyle recording."
        case .unableToStartSongRecording:
            return "Could not start recording the playing song."
        case .freestyleAudioFileMissing:
            return "Recorded audio file is missing."
        case .unableToStartFreestylePlayback:
            return "Could not play freestyle recording."
        }
    }
}

struct PitchSample: Equatable {
    let frequency: Double
    let amplitude: Double

    static let silence = PitchSample(frequency: 0, amplitude: 0)
}

@MainActor
final class AudioEngineService: NSObject, ObservableObject {
    @Published private(set) var pitchSample: PitchSample = .silence
    @Published private(set) var isRunning: Bool = false
    @Published private(set) var isRecordingFreestyle: Bool = false
    @Published private(set) var isRecordingSong: Bool = false
    @Published private(set) var isPlayingFreestyleAudio: Bool = false

    var onAudioInterruption: (@MainActor () -> Void)?
    var onRecorderEnded: (@MainActor () -> Void)?

    private lazy var engine: AudioEngine = {
        let engine = AudioEngine()
        NotificationCenter.default.publisher(for: .AVAudioEngineConfigurationChange, object: engine.avEngine)
            .receive(on: DispatchQueue.main)
            .sink { [weak self] _ in self?.handleEngineConfigurationChange() }
            .store(in: &cancellables)
        return engine
    }()
    private var tracker: PitchTap?
    private let updateInterval: TimeInterval = 0.05
    private var lastUpdateTime: TimeInterval = 0
    private var graphConfigured = false
    private var isStarting = false
    private var startReleaseWaiters: [CheckedContinuation<Void, Never>] = []
    private var inputRequestID = UUID()
    private var sourcePlaybackRequestID = UUID()

    private var freestyleRecorder: AVAudioRecorder?
    private var songRecorder: AVAudioRecorder?
    private var freestylePlayer: AVAudioPlayer?
    private var cancellables = Set<AnyCancellable>()

    private(set) var lastFreestyleRecordingDuration: TimeInterval = 0
    private(set) var lastSongRecordingDuration: TimeInterval = 0

    var frequency: Double { pitchSample.frequency }
    var amplitude: Double { pitchSample.amplitude }

    override init() {
        super.init()
        registerAudioLifecycleObservers()
    }

    nonisolated deinit {}

    func requestPermission(completion: @escaping @MainActor @Sendable (Bool) -> Void) {
        let handlePermission: @Sendable (Bool) -> Void = { granted in
            Task { @MainActor in
                completion(granted)
            }
        }
        AVAudioApplication.requestRecordPermission(completionHandler: handlePermission)
    }

    @MainActor
    func start() async throws {
        while isStarting {
            try Task.checkCancellation()
            await withCheckedContinuation { continuation in
                startReleaseWaiters.append(continuation)
            }
        }
        try Task.checkCancellation()
        guard !isRunning else { return }
        isStarting = true
        defer {
            isStarting = false
            let waiters = startReleaseWaiters
            startReleaseWaiters.removeAll()
            waiters.forEach { $0.resume() }
        }
        let requestID = inputRequestID

        try await configureAudioSession()
        guard inputRequestID == requestID else { throw CancellationError() }
        try Task.checkCancellation()
        if !graphConfigured {
            let outputFormat = engine.avEngine.outputNode.inputFormat(forBus: 0)
            engine.outputAudioFormat = outputFormat

            guard let input = engine.input else {
                throw AudioEngineServiceError.noInputNode
            }
            // PitchTap derives its sample rate from AudioKit's default settings.
            // Retain the input mixer's default format so its resampling agrees
            // with the tracker, including iOS 17's 44.1 kHz default.
            // Mute the mixer so live microphone audio is never monitored through the speaker.
            let mixer = Mixer(input)
            mixer.volume = 0
            mixer.outputFormat = outputFormat
            engine.output = mixer

            logAudioFormats(input: input)
            graphConfigured = true
        }

        guard let input = engine.input else { throw AudioEngineServiceError.noInputNode }
        if !engine.avEngine.isRunning {
            try engine.start()
        }
        tracker = PitchTap(input) { [weak self] pitches, amplitudes in
            let now = Date().timeIntervalSinceReferenceDate
            let frequency = Double(pitches.first ?? 0)
            let amplitude = Double(amplitudes.first ?? 0)
            Task { @MainActor [weak self] in
                guard let self, self.isRunning, self.inputRequestID == requestID,
                      now - self.lastUpdateTime >= self.updateInterval else { return }
                self.lastUpdateTime = now
                self.pitchSample = PitchSample(frequency: frequency, amplitude: amplitude)
            }
        }
        lastUpdateTime = 0
        tracker?.start()
        isRunning = true
    }

    func stop() {
        inputRequestID = UUID()
        guard isRunning else {
            pitchSample = .silence
            return
        }
        tracker?.stop()
        tracker = nil
        engine.stop()
        isRunning = false
        pitchSample = .silence
    }

    @MainActor
    func startFreestyleRecording(to url: URL) async throws {
        guard !isRecordingFreestyle else { return }
        let requestID = inputRequestID
        try await AppAudioSession.activate(configureInput: !isRunning)
        guard inputRequestID == requestID else { throw CancellationError() }
        try Task.checkCancellation()
        guard !isRecordingFreestyle else { return }
        stopFreestyleAudio()

        let directory = url.deletingLastPathComponent()
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)

        if FileManager.default.fileExists(atPath: url.path) {
            try? FileManager.default.removeItem(at: url)
        }

        let settings: [String: Any] = [
            AVFormatIDKey: Int(kAudioFormatMPEG4AAC),
            AVSampleRateKey: 44_100,
            AVNumberOfChannelsKey: 1,
            AVEncoderAudioQualityKey: AVAudioQuality.high.rawValue
        ]

        let recorder = try AVAudioRecorder(url: url, settings: settings)
        recorder.delegate = self
        recorder.prepareToRecord()

        guard recorder.record() else {
            throw AudioEngineServiceError.unableToStartFreestyleRecording
        }

        freestyleRecorder = recorder
        isRecordingFreestyle = true
        lastFreestyleRecordingDuration = 0
    }

    func stopFreestyleRecording() {
        guard let recorder = freestyleRecorder else { return }
        recorder.delegate = nil
        lastFreestyleRecordingDuration = finishRecording(recorder)
        freestyleRecorder = nil
        isRecordingFreestyle = false
    }

    @MainActor
    func startSongRecording(to url: URL) async throws {
        guard !isRecordingSong else { return }
        // Release the live input graph while the song recorder captures microphone audio.
        stop()
        let requestID = inputRequestID
        try await configureAudioSession()
        guard inputRequestID == requestID else { throw CancellationError() }
        try Task.checkCancellation()
        guard !isRecordingSong else { return }
        stopFreestyleAudio()

        let directory = url.deletingLastPathComponent()
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        if FileManager.default.fileExists(atPath: url.path) {
            try FileManager.default.removeItem(at: url)
        }

        let settings: [String: Any] = [
            AVFormatIDKey: Int(kAudioFormatMPEG4AAC),
            AVSampleRateKey: 44_100,
            AVNumberOfChannelsKey: 1,
            AVEncoderAudioQualityKey: AVAudioQuality.high.rawValue
        ]
        let recorder = try AVAudioRecorder(url: url, settings: settings)
        recorder.delegate = self
        recorder.prepareToRecord()
        guard recorder.record() else {
            throw AudioEngineServiceError.unableToStartSongRecording
        }
        songRecorder = recorder
        lastSongRecordingDuration = 0
        isRecordingSong = true
    }

    func stopSongRecording() {
        guard let recorder = songRecorder else { return }
        recorder.delegate = nil
        lastSongRecordingDuration = finishRecording(recorder)
        songRecorder = nil
        isRecordingSong = false
    }

    private func finishRecording(_ recorder: AVAudioRecorder) -> TimeInterval {
        let liveDuration = recorder.isRecording ? recorder.currentTime : 0
        let url = recorder.url
        recorder.stop()
        return Self.finalizedRecordingDuration(at: url) ?? liveDuration
    }

    static func finalizedRecordingDuration(at url: URL) -> TimeInterval? {
        guard let file = try? AVAudioFile(forReading: url),
              file.processingFormat.sampleRate > 0, file.length > 0 else { return nil }
        return Double(file.length) / file.processingFormat.sampleRate
    }

    @MainActor
    func playFreestyleAudio(from url: URL) async throws {
        guard FileManager.default.fileExists(atPath: url.path) else {
            throw AudioEngineServiceError.freestyleAudioFileMissing
        }

        stop()
        stopFreestyleAudio()
        let requestID = sourcePlaybackRequestID
        try await AppAudioSession.activate()
        guard sourcePlaybackRequestID == requestID else { return }
        try Task.checkCancellation()

        let player = try AVAudioPlayer(contentsOf: url)
        player.delegate = self
        guard player.prepareToPlay() else {
            throw AudioEngineServiceError.unableToStartFreestylePlayback
        }

        // Retain the player before starting it so its audio queue cannot be released
        // during the transition out of a system importer or media picker.
        freestylePlayer = player

        guard player.play() else {
            freestylePlayer = nil
            throw AudioEngineServiceError.unableToStartFreestylePlayback
        }

        isPlayingFreestyleAudio = true
    }

    func stopFreestyleAudio() {
        sourcePlaybackRequestID = UUID()
        freestylePlayer?.stop()
        freestylePlayer = nil
        isPlayingFreestyleAudio = false
    }

    private func registerAudioLifecycleObservers() {
        let center = NotificationCenter.default

        center.publisher(for: AVAudioSession.interruptionNotification)
            .receive(on: DispatchQueue.main)
            .sink { [weak self] notification in
                let rawType = notification.userInfo?[AVAudioSessionInterruptionTypeKey] as? UInt
                self?.handleSessionInterruption(rawType: rawType)
            }
            .store(in: &cancellables)

        center.publisher(for: AVAudioSession.routeChangeNotification)
            .receive(on: DispatchQueue.main)
            .sink { [weak self] notification in
                let rawReason = notification.userInfo?[AVAudioSessionRouteChangeReasonKey] as? UInt
                self?.handleRouteChange(rawReason: rawReason)
            }
            .store(in: &cancellables)
    }

    private func handleSessionInterruption(rawType: UInt?) {
        guard let rawType,
              let type = AVAudioSession.InterruptionType(rawValue: rawType),
              type == .began else { return }

        // Finalize microphone recordings before resetting either audio graph.
        onAudioInterruption?()
        stop()
        stopFreestyleAudio()
    }

    private func handleRouteChange(rawReason: UInt?) {
        guard let rawReason,
              let reason = AVAudioSession.RouteChangeReason(rawValue: rawReason) else { return }
        switch reason {
        case .newDeviceAvailable, .oldDeviceUnavailable, .categoryChange, .override:
            graphConfigured = false
            if isRunning {
                stop()
            }
        default:
            break
        }
    }

    private func handleEngineConfigurationChange() {
        graphConfigured = false
        if isRunning {
            stop()
        }
    }

    private func configureAudioSession() async throws {
        try await AppAudioSession.activate(configureInput: true)
    }

    private func logAudioFormats(input: Node) {
        let session = AVAudioSession.sharedInstance()
        let inputFormat = input.avAudioNode.inputFormat(forBus: 0)
        let outputFormat = engine.output?.avAudioNode.outputFormat(forBus: 0)
        let outputNodeInput = engine.avEngine.outputNode.inputFormat(forBus: 0)
        let outputNodeOutput = engine.avEngine.outputNode.outputFormat(forBus: 0)
        print("AudioSession sampleRate=\(session.sampleRate) trackerSampleRate=\(input.avAudioNode.outputFormat(forBus: 0).sampleRate) inputChannels=\(inputFormat.channelCount) inputInterleaved=\(inputFormat.isInterleaved) outputChannels=\(outputFormat?.channelCount ?? 0) outputInterleaved=\(outputFormat?.isInterleaved ?? false)")
        print("OutputNode inputChannels=\(outputNodeInput.channelCount) inputInterleaved=\(outputNodeInput.isInterleaved) outputChannels=\(outputNodeOutput.channelCount) outputInterleaved=\(outputNodeOutput.isInterleaved)")
    }
}

extension AudioEngineService: AVAudioRecorderDelegate {
    nonisolated func audioRecorderDidFinishRecording(_ recorder: AVAudioRecorder, successfully flag: Bool) {
        handleRecorderEnded(recorder)
    }

    nonisolated func audioRecorderEncodeErrorDidOccur(_ recorder: AVAudioRecorder, error: Error?) {
        handleRecorderEnded(recorder)
    }

    private nonisolated func handleRecorderEnded(_ recorder: AVAudioRecorder) {
        Task { @MainActor [weak self] in
            guard let self,
                  self.freestyleRecorder === recorder || self.songRecorder === recorder else { return }
            self.onRecorderEnded?()
        }
    }
}

extension AudioEngineService: AVAudioPlayerDelegate {
    nonisolated func audioPlayerDidFinishPlaying(_ player: AVAudioPlayer, successfully flag: Bool) {
        Task { @MainActor [weak self] in
            guard let self, self.freestylePlayer === player else { return }
            self.freestylePlayer = nil
            self.isPlayingFreestyleAudio = false
        }
    }
}
