import Combine
import AVFoundation
import Foundation
import SwiftUI

private struct PracticeLiveState: Equatable {
    var matchState: NoteMatchState = .idle
    var detectedPitch: NotePitch?
}

// Shared by the UI and analysis queue; the lock, not an actor, protects its state.
nonisolated private final class AnalysisCancellationToken: @unchecked Sendable {
    private let lock = NSLock()
    private var cancelled = false

    func cancel() {
        lock.lock()
        cancelled = true
        lock.unlock()
    }

    var isCancelled: Bool {
        lock.lock()
        defer { lock.unlock() }
        return cancelled
    }
}

final class PracticeViewModel: ObservableObject {
    @Published var songs: [HarmonicaSong] = []
    @Published var selectedSong: HarmonicaSong?
    @Published var attemptCount: Int = 0
    @Published var currentNoteIndex: Int = 0
    @Published private var liveState = PracticeLiveState()
    @Published private(set) var acceptedNoteCount: Int = 0
    @Published var sensitivity: Double = 0.035
    @Published var selectedLayout: HarmonicaLayout = .diatonicC
    @Published var selectedKey: String = "C"

    @Published var isFreestyleMode: Bool = false
    @Published private(set) var isFreestyleRecording: Bool = false
    @Published private(set) var isFreestylePlayingAudio: Bool = false
    @Published private(set) var isReferenceNotePlaying: Bool = false
    @Published private(set) var isSynthesizedCoverPlaying: Bool = false
    @Published private(set) var freestyleElapsed: TimeInterval = 0
    @Published private(set) var isImportingSong: Bool = false
    @Published private(set) var lastSuccessfulFreestyleRecordingID: UUID?
    @Published private(set) var lastSuccessfulSongImportID: UUID?
    @Published private(set) var isRecordingSong: Bool = false
    @Published private(set) var songRecordingElapsed: TimeInterval = 0
    @Published var songLinkErrorMessage: String?
    @Published private(set) var recoverableSongTakes: [RecoverableSongTake] = []
    @Published private(set) var isAudioRunning: Bool = false
    @Published private(set) var isPracticeComplete: Bool = false
    @Published private(set) var isCalibratingSensitivity: Bool = false
    @Published private(set) var importProgress: Double?
    @Published private(set) var successfulSongImports = 0
    @Published var requiresImportUnlock = false
    var hasFullAccess = false

    @Published private(set) var bundledSongs: [HarmonicaSong] = []
    @Published private(set) var freestyleRecordings: [FreestyleRecording] = []
    @Published private(set) var recordingBySongId: [String: FreestyleRecording] = [:]
    @Published var noticeMessage: String?

    lazy var audioService = AudioEngineService()
    lazy var notePlaybackService = NotePlaybackService()
    let toleranceModel = AttemptToleranceModel(startCents: 30, targetCents: 15, attemptsToTarget: 20)

    private let evaluator: NoteEvaluation
    private let recordingStore: FreestyleRecordingStore
    private let libraryImportAllowance: LibraryImportAllowance

    private var hitStreak: Int = 0
    private var hitHoldStartTime: Date?
    private var requiresRearticulationForNote: String?
    // Tight-loop fallback count (~300 ms at 50 ms hops) when callers omit explicit timestamps.
    private let sustainedHitSampleCount = 6
    private let sustainedHitDuration: TimeInterval = 0.25
    private var cancellables = Set<AnyCancellable>()
    private let shouldBindAudioService: Bool

    private var freestyleTimer: AnyCancellable?
    private var freestyleStartDate: Date?
    private var freestyleCurrentNote: NotePitch?
    private var freestyleCurrentHole: HarmonicaHole?
    private var freestyleCurrentNoteStart: Date?
    private var freestyleInvalidSince: Date?
    private var freestyleCapturedEvents: [HarmonicaNoteEvent] = []
    private var activeFreestyleTake: RecoverableSongTake?
    private var songRecordingTimer: AnyCancellable?
    private var songRecordingStartDate: Date?
    private var activeSongTake: RecoverableSongTake?
    private var calibrationAmplitudes: [Double] = []
    private var calibrationTask: Task<Void, Never>?
    private var noticeTask: Task<Void, Never>?
    private var activeImportOperationID: UUID?
    private var activeAnalyzedTakeID: UUID?
    private var importCancellationToken: AnalysisCancellationToken?
    private var linkImportTask: Task<Void, Never>?
    private var libraryExporter: AVAssetExportSession?
    private var suppressLayoutSyncForNextSelection = false

    var matchState: NoteMatchState {
        get { liveState.matchState }
        set { updateLiveState(PracticeLiveState(matchState: newValue, detectedPitch: liveState.detectedPitch)) }
    }

    var detectedPitch: NotePitch? {
        get { liveState.detectedPitch }
        set { updateLiveState(PracticeLiveState(matchState: liveState.matchState, detectedPitch: newValue)) }
    }

    var canCancelSongImport: Bool {
        importCancellationToken != nil || linkImportTask != nil || libraryExporter != nil
    }

    var recoverableSongTake: RecoverableSongTake? {
        guard !isImportingSong, !isRecordingSong, !isFreestyleRecording else { return nil }
        return recoverableSongTakes.first
    }

    init(
        recordingStore: FreestyleRecordingStore = .shared,
        libraryImportAllowance: LibraryImportAllowance = LibraryImportAllowance(),
        enableAudioBindings: Bool? = nil
    ) {
        let runningTests = ProcessInfo.processInfo.environment["XCTestConfigurationFilePath"] != nil
            || NSClassFromString("XCTestCase") != nil
        self.shouldBindAudioService = enableAudioBindings ?? !runningTests
        self.recordingStore = recordingStore
        self.libraryImportAllowance = libraryImportAllowance
        self.evaluator = NoteEvaluation(toleranceModel: toleranceModel)

        bundledSongs = SongLibrary.loadBundledSongs()
        freestyleRecordings = recordingStore.loadAll()
        recoverableSongTakes = recordingStore.loadPendingTakes()
        successfulSongImports = libraryImportAllowance.count(
            existingLibrarySongs: freestyleRecordings.filter { $0.source.countsTowardImportAllowance }.count
        )
        rebuildMergedSongs(keepCurrentSelection: false)

        if shouldBindAudioService {
            bindAudioService()
        }
    }

    // AnyCancellable cancels when released. All subscriptions capture this model
    // weakly, so teardown needs no actor-isolated work in a nonisolated deinit.
    nonisolated deinit {}

    var currentSongNotes: [HarmonicaNoteEvent] {
        selectedSong?.notes ?? []
    }

    var currentTargetNote: String? {
        guard currentNoteIndex < currentSongNotes.count else { return nil }
        return currentSongNotes[currentNoteIndex].note
    }

    var currentTargetHole: HarmonicaHole? {
        guard let event = currentTargetEvent else { return nil }
        return selectedLayout.resolvedHole(for: event)
    }

    var selectedRecording: FreestyleRecording? {
        guard let selectedSong else { return nil }
        return recordingBySongId[selectedSong.id]
    }

    var selectedSongIsFreestyle: Bool {
        selectedRecording != nil
    }

    var selectedFreestyleHasAudio: Bool {
        selectedRecording?.hasAudioPlayback == true
    }

    var selectedFreestyleHasPlayableNotes: Bool {
        guard let recording = selectedRecording else { return true }
        return !recording.notes.isEmpty
    }

    var selectedSongHasPlayableNotes: Bool {
        !currentSongNotes.isEmpty
    }

    var selectedRecordingIsImportedSong: Bool {
        guard let source = selectedRecording?.source else { return false }
        return source == .importedSong || source == .musicLibrary
            || source == .recordedSong || source == .linkedSong
    }

    var currentTargetEvent: HarmonicaNoteEvent? {
        guard currentNoteIndex >= 0, currentNoteIndex < currentSongNotes.count else { return nil }
        return currentSongNotes[currentNoteIndex]
    }

    func recording(for song: HarmonicaSong) -> FreestyleRecording? {
        recordingBySongId[song.id]
    }

    func restoreSavedSongSelection(_ song: HarmonicaSong) {
        suppressLayoutSyncForNextSelection = true
        selectedSong = song
    }

    func reloadFreestyleRecordings() {
        freestyleRecordings = recordingStore.loadAll()
        rebuildMergedSongs(keepCurrentSelection: true)
    }

    func enterFreestyleMode() {
        isFreestyleMode = true
        updateLiveState(PracticeLiveState())
        currentNoteIndex = 0
        isPracticeComplete = false
        hitStreak = 0
        hitHoldStartTime = nil
        requiresRearticulationForNote = nil
    }

    func exitFreestyleMode() {
        isFreestyleMode = false
        if isFreestylePlayingAudio {
            stopSelectedFreestyleAudio()
        }
    }

    func selectSongForGuidedPractice(_ song: HarmonicaSong) throws {
        if isFreestyleRecording {
            _ = try stopFreestyleRecordingAndSave(selectSavedSong: false)
        }
        exitFreestyleMode()
        selectedSong = song
    }

    func startNewAttempt() {
        attemptCount += 1
        currentNoteIndex = 0
        updateLiveState(PracticeLiveState())
        isPracticeComplete = false
        hitStreak = 0
        hitHoldStartTime = nil
        requiresRearticulationForNote = nil
    }

    func handleFrequency(_ frequency: Double, amplitude: Double, timestamp: Date? = nil) {
        if isCalibratingSensitivity {
            calibrationAmplitudes.append(max(0, amplitude))
        }

        let hasFrequencySignal = frequency > 20 && frequency < 5_000
        let hasAmplitudeSignal = amplitude >= sensitivity

        guard hasFrequencySignal && hasAmplitudeSignal else {
            if isFreestyleRecording {
                processFreestyleCapture(pitch: nil, timestamp: timestamp ?? Date())
            }
            updateLiveState(PracticeLiveState())
            hitStreak = 0
            hitHoldStartTime = nil
            requiresRearticulationForNote = nil
            return
        }

        let detectedPitch = NoteMapper.pitch(for: frequency)

        if isFreestyleRecording {
            processFreestyleCapture(pitch: detectedPitch, timestamp: timestamp ?? Date())
        }

        guard let detectedPitch else {
            updateLiveState(PracticeLiveState())
            hitStreak = 0
            hitHoldStartTime = nil
            requiresRearticulationForNote = nil
            return
        }

        guard !isReferenceNotePlaying, !isSynthesizedCoverPlaying, !isFreestylePlayingAudio else {
            updateLiveState(PracticeLiveState(matchState: .idle, detectedPitch: detectedPitch))
            hitStreak = 0
            hitHoldStartTime = nil
            return
        }

        if isFreestyleMode {
            updateLiveState(PracticeLiveState(matchState: .idle, detectedPitch: detectedPitch))
            hitStreak = 0
            hitHoldStartTime = nil
            return
        }

        guard !isPracticeComplete, let targetNote = currentTargetNote else { return }

        if let required = requiresRearticulationForNote {
            if detectedPitch.fullName == required {
                updateLiveState(PracticeLiveState(matchState: .idle, detectedPitch: detectedPitch))
                hitStreak = 0
                hitHoldStartTime = nil
                return
            }
            requiresRearticulationForNote = nil
        }

        let evaluation = evaluator.evaluate(detected: detectedPitch, targetNote: targetNote, attempt: attemptCount)
        updateLiveState(PracticeLiveState(matchState: evaluation, detectedPitch: detectedPitch))

        if evaluation == .hit {
            hitStreak += 1
            let shouldAdvance: Bool
            if let timestamp {
                if hitHoldStartTime == nil {
                    hitHoldStartTime = timestamp
                }
                let elapsed = timestamp.timeIntervalSince(hitHoldStartTime ?? timestamp)
                shouldAdvance = hitStreak >= 2 && elapsed >= sustainedHitDuration
            } else {
                shouldAdvance = hitStreak >= sustainedHitSampleCount
            }

            if shouldAdvance {
                let previousNote = currentTargetNote
                acceptedNoteCount += 1
                advanceNote()
                hitStreak = 0
                hitHoldStartTime = nil
                if !isPracticeComplete, currentTargetNote == previousNote {
                    requiresRearticulationForNote = previousNote
                }
            }
        } else {
            hitStreak = 0
            hitHoldStartTime = nil
        }
    }

    func handleSelectedSongChange(from oldSong: HarmonicaSong?, to newSong: HarmonicaSong?) {
        let shouldSuppressLayoutSync = suppressLayoutSyncForNextSelection
        suppressLayoutSyncForNextSelection = false
        guard oldSong?.id != newSong?.id else { return }
        if shouldBindAudioService {
            notePlaybackService.stop()
            stopSelectedFreestyleAudio()
        }
        currentNoteIndex = 0
        hitStreak = 0
        hitHoldStartTime = nil
        requiresRearticulationForNote = nil
        updateLiveState(PracticeLiveState())
        isPracticeComplete = false

        if isFreestyleRecording {
            do {
                try stopFreestyleRecordingAndSave(selectSavedSong: false)
                scheduleNotice("Freestyle recording saved before switching songs.")
            } catch {
                scheduleNotice("Could not save current freestyle recording.")
            }
        }

        if let newSong, let recording = recordingBySongId[newSong.id] {
            selectedKey = recording.key
            if !shouldSuppressLayoutSync,
               let recordedLayout = HarmonicaLayout(rawValue: recording.layoutRawValue) {
                selectedLayout = recordedLayout
            }
            if recording.notes.isEmpty && noticeMessage == nil {
                scheduleNotice("This saved recording has no captured notes.")
            }
        }
    }

    @MainActor
    func startFreestyleRecording() async throws {
        guard activeFreestyleTake == nil, isFreestyleMode else { return }

        let recordingID = UUID()
        let createdAt = Date()
        let take = RecoverableSongTake(
            id: recordingID,
            title: FreestyleRecording.makeTitle(for: createdAt, id: recordingID),
            createdAt: createdAt,
            audioFileName: "\(recordingID.uuidString).m4a",
            key: selectedKey,
            layoutRawValue: selectedLayout.rawValue,
            isFreestyle: true
        )
        try recordingStore.savePendingTake(take)
        activeFreestyleTake = take
        do {
            try await audioService.startFreestyleRecording(to: recordingStore.audioURL(forFileName: take.audioFileName))
            guard isFreestyleMode else { throw CancellationError() }
        } catch {
            audioService.stopFreestyleRecording()
            activeFreestyleTake = nil
            try? recordingStore.discardPendingTake(take)
            throw error
        }
        freestyleCapturedEvents = []
        freestyleCurrentNote = nil
        freestyleCurrentHole = nil
        freestyleCurrentNoteStart = nil
        freestyleInvalidSince = nil
        freestyleStartDate = Date()
        freestyleElapsed = 0

        freestyleTimer?.cancel()
        freestyleTimer = Timer.publish(every: 0.25, on: .main, in: .common)
            .autoconnect()
            .sink { [weak self] now in
                guard let self, let start = self.freestyleStartDate else { return }
                let elapsed = now.timeIntervalSince(start)
                if Int(elapsed.rounded(.down)) != Int(self.freestyleElapsed.rounded(.down)) {
                    self.freestyleElapsed = elapsed
                }
            }
    }

    @discardableResult
    func stopFreestyleRecordingAndSave(
        selectSavedSong: Bool = true,
        interrupted: Bool = false
    ) throws -> FreestyleRecording? {
        guard isFreestyleRecording, var take = activeFreestyleTake else { return nil }

        audioService.stopFreestyleRecording()
        finalizeFreestyleCurrentEvent(at: freestyleInvalidSince ?? Date())

        freestyleTimer?.cancel()
        freestyleTimer = nil

        let recordingDuration = audioService.lastFreestyleRecordingDuration
        freestyleElapsed = recordingDuration
        let captured = freestyleCapturedEvents
        defer { resetFreestyleCaptureState() }
        if captured.isEmpty && recordingDuration > 0 && recordingDuration < 1, !interrupted {
            try discardTake(take)
            scheduleNotice("Recording too short to save.")
            return nil
        }

        take.duration = recordingDuration
        take.capturedNotes = captured
        let recording = makeRecording(from: take)
        guard recording.hasAudioPlayback || !captured.isEmpty else {
            try discardTake(take)
            scheduleNotice("Recording stopped before audio was available.")
            return nil
        }
        do {
            try recordingStore.savePendingTake(take)
            try recordingStore.save(recording)
        } catch {
            preserveTake(take, message: "Could not save the freestyle recording: \(error.localizedDescription)")
            throw error
        }

        lastSuccessfulFreestyleRecordingID = recording.id
        freestyleRecordings = recordingStore.loadAll()
        rebuildMergedSongs(keepCurrentSelection: !selectSavedSong)

        if selectSavedSong, let justSaved = songs.first(where: { $0.id == recording.asSong.id }) {
            selectedSong = justSaved
            currentNoteIndex = 0
        }

        if captured.isEmpty {
            scheduleNotice("Audio saved. No valid harmonica notes were captured.")
        }

        return recording
    }

    @MainActor
    func playSelectedFreestyleAudio() async throws {
        guard let recording = selectedRecording else { return }
        guard let audioURL = recordingStore.audioURL(for: recording) else {
            scheduleNotice("This freestyle session is notes-only.")
            return
        }
        notePlaybackService.stop()
        try await audioService.playFreestyleAudio(from: audioURL)
    }

    func stopSelectedFreestyleAudio() {
        audioService.stopFreestyleAudio()
    }

    @MainActor
    func playCurrentReferenceNote() async throws {
        guard let event = currentTargetEvent else { return }
        if isFreestylePlayingAudio {
            stopSelectedFreestyleAudio()
        }
        try await notePlaybackService.play(noteName: event.note, duration: event.duration)
    }

    func stopCurrentReferenceNote() {
        notePlaybackService.stop()
    }

    @MainActor
    func playSelectedSynthesizedCover() async throws {
        guard let selectedSong else { return }
        if isFreestylePlayingAudio {
            stopSelectedFreestyleAudio()
        }
        try await notePlaybackService.play(events: selectedSong.notes)
    }

    func stopSelectedSynthesizedCover() {
        notePlaybackService.stop()
    }

    func renameRecording(id: UUID, to title: String) throws {
        guard let renamed = try recordingStore.rename(id: id, to: title) else {
            scheduleNotice("Enter a name before saving.")
            return
        }

        let targetSongID = renamed.asSong.id
        let wasSelected = selectedSong?.id == targetSongID
        freestyleRecordings = recordingStore.loadAll()
        rebuildMergedSongs(keepCurrentSelection: !wasSelected)
        if wasSelected {
            selectedSong = songs.first(where: { $0.id == targetSongID })
        }
        scheduleNotice("Renamed to “\(renamed.title)”.")
    }

    func deleteRecording(id: UUID) throws {
        let targetSongID = "recording:\(id.uuidString)"
        let title = recordingBySongId[targetSongID]?.title
            ?? freestyleRecordings.first(where: { $0.id == id })?.title
            ?? "Recording"
        let wasSelected = selectedSong?.id == targetSongID
        if wasSelected && isFreestylePlayingAudio {
            stopSelectedFreestyleAudio()
        }
        defer { reloadFreestyleRecordings() }
        do {
            try recordingStore.delete(id: id)
            scheduleNotice("“\(title)” was deleted.")
        } catch FreestyleRecordingStoreError.audioRemovalPending {
            scheduleNotice(FreestyleRecordingStoreError.audioRemovalPending.localizedDescription)
        }
    }

    func renameSelectedRecording(to title: String) throws {
        guard let recording = selectedRecording else { return }
        try renameRecording(id: recording.id, to: title)
    }

    func deleteSelectedRecording() throws {
        guard let recording = selectedRecording else { return }
        try deleteRecording(id: recording.id)
    }

    @discardableResult
    func authorizeSongImport() -> Bool {
        guard hasFullAccess || successfulSongImports < LibraryImportAllowance.freeSongCount else {
            requiresImportUnlock = true
            return false
        }
        return true
    }

    func importSong(
        from sourceURL: URL,
        titleOverride: String? = nil,
        source: RecordingSource = .importedSong,
        deleteSourceOnCompletion: Bool = false
    ) {
        guard !isImportingSong, !isRecordingSong,
              !source.countsTowardImportAllowance || authorizeSongImport() else {
            if deleteSourceOnCompletion { try? FileManager.default.removeItem(at: sourceURL) }
            return
        }
        let operationID = UUID()
        runLocalFileImport(
            from: sourceURL,
            titleOverride: titleOverride,
            source: source,
            operationID: operationID,
            isSecurityScoped: !deleteSourceOnCompletion,
            deleteSourceOnCompletion: deleteSourceOnCompletion
        )
    }

    private func runLocalFileImport(
        from sourceURL: URL,
        titleOverride: String?,
        source: RecordingSource,
        operationID: UUID,
        isSecurityScoped: Bool,
        deleteSourceOnCompletion: Bool
    ) {
        let recordingID = UUID()
        let fileExtension = sourceURL.pathExtension.isEmpty ? "m4a" : sourceURL.pathExtension.lowercased()
        let audioFileName = "\(recordingID.uuidString).\(fileExtension)"
        let destinationURL = recordingStore.audioURL(forFileName: audioFileName)
        let title = titleOverride?.trimmingCharacters(in: .whitespacesAndNewlines).nilIfEmpty
            ?? sourceURL.deletingPathExtension().lastPathComponent
        let layout = selectedLayout
        let key = selectedKey

        activeImportOperationID = operationID
        isImportingSong = true
        importProgress = 0
        let cancellationToken = AnalysisCancellationToken()
        importCancellationToken = cancellationToken

        let didAccess = isSecurityScoped ? sourceURL.startAccessingSecurityScopedResource() : false

        DispatchQueue.global(qos: .userInitiated).async { [weak self] in
            defer {
                if didAccess {
                    sourceURL.stopAccessingSecurityScopedResource()
                }
                if deleteSourceOnCompletion {
                    try? FileManager.default.removeItem(at: sourceURL)
                }
            }

            guard !cancellationToken.isCancelled else { return }

            do {
                try FileManager.default.createDirectory(
                    at: destinationURL.deletingLastPathComponent(),
                    withIntermediateDirectories: true
                )
                if FileManager.default.fileExists(atPath: destinationURL.path) {
                    try FileManager.default.removeItem(at: destinationURL)
                }
                if deleteSourceOnCompletion {
                    try FileManager.default.moveItem(at: sourceURL, to: destinationURL)
                } else {
                    try FileManager.default.copyItem(at: sourceURL, to: destinationURL)
                }
            } catch {
                try? FileManager.default.removeItem(at: destinationURL)
                DispatchQueue.main.async { [weak self] in
                    guard let self, self.activeImportOperationID == operationID else { return }
                    self.finishSongImport()
                    self.scheduleNotice("Could not add that audio file: \(error.localizedDescription)")
                }
                return
            }

            Self.analyzePreparedFile(
                url: destinationURL,
                recordingID: recordingID,
                title: title,
                audioFileName: audioFileName,
                key: key,
                layout: layout,
                source: source,
                operationID: operationID,
                cancellationToken: cancellationToken,
                viewModel: self
            )
        }
    }

    func importSongFromMusicLibrary(assetURL: URL, title: String) {
        guard !isImportingSong, !isRecordingSong else { return }
        guard authorizeSongImport() else { return }

        let operationID = UUID()
        activeImportOperationID = operationID
        isImportingSong = true
        importProgress = nil

        let temporaryURL = FileManager.default.temporaryDirectory
            .appendingPathComponent("harmonica-library-\(UUID().uuidString).m4a")
        let asset = AVURLAsset(url: assetURL)
        guard let exporter = AVAssetExportSession(asset: asset, presetName: AVAssetExportPresetAppleM4A) else {
            isImportingSong = false
            activeImportOperationID = nil
            scheduleNotice("That library song cannot be exported. It may be protected or stored only in the cloud.")
            return
        }
        exporter.outputURL = temporaryURL
        exporter.outputFileType = .m4a
        libraryExporter = exporter

        exporter.exportAsynchronously { [weak self] in
            Task { @MainActor [weak self] in
                guard let self,
                      self.activeImportOperationID == operationID,
                      let activeExporter = self.libraryExporter,
                      activeExporter.outputURL == temporaryURL else {
                    try? FileManager.default.removeItem(at: temporaryURL)
                    return
                }
                self.libraryExporter = nil
                guard activeExporter.status == .completed else {
                    try? FileManager.default.removeItem(at: temporaryURL)
                    self.isImportingSong = false
                    self.activeImportOperationID = nil
                    self.scheduleNotice("That song could not be opened. Download an unprotected copy to the device or choose it from Files.")
                    return
                }
                self.runLocalFileImport(
                    from: temporaryURL,
                    titleOverride: title,
                    source: .musicLibrary,
                    operationID: operationID,
                    isSecurityScoped: false,
                    deleteSourceOnCompletion: true
                )
            }
        }
    }

    @MainActor
    func startSongRecording(title: String) async throws {
        guard !isRecordingSong, !isImportingSong else { return }
        guard authorizeSongImport() else { return }
        if isFreestyleRecording {
            _ = try stopFreestyleRecordingAndSave(selectSavedSong: false)
        }
        notePlaybackService.stop()
        guard activeSongTake == nil else { return }
        let id = UUID()
        let createdAt = Date()
        let fallbackTitle = "Recorded Song • \(DateFormatter.localizedString(from: createdAt, dateStyle: .medium, timeStyle: .short))"
        let take = RecoverableSongTake(
            id: id,
            title: title.trimmingCharacters(in: .whitespacesAndNewlines).nilIfEmpty ?? fallbackTitle,
            createdAt: createdAt,
            audioFileName: "\(id.uuidString).m4a",
            key: selectedKey,
            layoutRawValue: selectedLayout.rawValue,
            isFreestyle: false
        )
        try Task.checkCancellation()
        try recordingStore.savePendingTake(take)
        activeSongTake = take
        do {
            try await audioService.startSongRecording(to: recordingStore.audioURL(forFileName: take.audioFileName))
            try Task.checkCancellation()
        } catch {
            audioService.stopSongRecording()
            activeSongTake = nil
            try? recordingStore.discardPendingTake(take)
            throw error
        }

        songRecordingStartDate = Date()
        songRecordingElapsed = 0
        isRecordingSong = true
        songRecordingTimer?.cancel()
        songRecordingTimer = Timer.publish(every: 0.25, on: .main, in: .common)
            .autoconnect()
            .sink { [weak self] now in
                guard let self, let start = self.songRecordingStartDate else { return }
                let elapsed = now.timeIntervalSince(start)
                if Int(elapsed.rounded(.down)) != Int(self.songRecordingElapsed.rounded(.down)) {
                    self.songRecordingElapsed = elapsed
                }
            }
    }

    func stopSongRecordingAndAnalyze() throws {
        guard let take = finishSongRecording() else { return }
        if take.duration > 0, take.duration < 1 {
            try discardTake(take)
            scheduleNotice("Recording too short to analyze.")
            return
        }

        preserveTake(take, message: "This recording is ready to analyze or save.")
        analyzeRecordedSongFile(take)
    }

    private func finishSongRecording() -> RecoverableSongTake? {
        guard isRecordingSong, var take = activeSongTake else { return nil }
        audioService.stopSongRecording()
        take.duration = audioService.lastSongRecordingDuration
        songRecordingElapsed = take.duration
        songRecordingTimer?.cancel()
        songRecordingTimer = nil
        activeSongTake = nil
        songRecordingStartDate = nil
        isRecordingSong = false
        return take
    }

    private func analyzeRecordedSongFile(_ take: RecoverableSongTake) {
        let url = recordingStore.audioURL(forFileName: take.audioFileName)
        let layout = HarmonicaLayout(rawValue: take.layoutRawValue) ?? selectedLayout
        let operationID = UUID()
        activeImportOperationID = operationID
        activeAnalyzedTakeID = take.id
        isImportingSong = true
        importProgress = 0
        let cancellationToken = AnalysisCancellationToken()
        importCancellationToken = cancellationToken

        DispatchQueue.global(qos: .userInitiated).async { [weak self] in
            Self.analyzePreparedFile(
                url: url,
                recordingID: take.id,
                title: take.title,
                audioFileName: take.audioFileName,
                key: take.key,
                layout: layout,
                source: .recordedSong,
                operationID: operationID,
                cancellationToken: cancellationToken,
                pendingTake: take,
                viewModel: self
            )
        }
    }

    private nonisolated static func analyzePreparedFile(
        url: URL,
        recordingID: UUID,
        title: String,
        audioFileName: String,
        key: String,
        layout: HarmonicaLayout,
        source: RecordingSource,
        operationID: UUID,
        cancellationToken: AnalysisCancellationToken,
        pendingTake: RecoverableSongTake? = nil,
        viewModel: PracticeViewModel?
    ) {
        var lastReportedProgress = -1.0
        do {
            let analysis = try ImportedSongAnalyzer().analyze(
                url: url,
                layout: layout,
                progress: { progress in
                    guard progress - lastReportedProgress >= 0.01 || progress >= 1 else { return }
                    lastReportedProgress = progress
                    DispatchQueue.main.async {
                        guard let viewModel,
                              viewModel.activeImportOperationID == operationID,
                              viewModel.importCancellationToken === cancellationToken else { return }
                        viewModel.importProgress = progress
                    }
                },
                shouldCancel: { cancellationToken.isCancelled }
            )

            DispatchQueue.main.async {
                guard let viewModel,
                      viewModel.activeImportOperationID == operationID,
                      viewModel.importCancellationToken === cancellationToken,
                      !cancellationToken.isCancelled else {
                    if pendingTake == nil {
                        try? FileManager.default.removeItem(at: url)
                    }
                    return
                }

                let recording = FreestyleRecording(
                    id: recordingID,
                    title: title,
                    createdAt: pendingTake?.createdAt ?? Date(),
                    key: key,
                    layoutRawValue: layout.rawValue,
                    audioFileName: audioFileName,
                    notes: analysis.notes,
                    duration: analysis.duration,
                    source: source,
                    arrangement: analysis.arrangement
                )

                do {
                    let previousLibrarySongCount = viewModel.freestyleRecordings
                        .filter { $0.source.countsTowardImportAllowance }
                        .count
                    try viewModel.recordingStore.save(recording)
                    if source.countsTowardImportAllowance {
                        viewModel.successfulSongImports = viewModel.libraryImportAllowance.recordSuccessfulImport(
                            existingLibrarySongs: previousLibrarySongCount
                        )
                    }
                    viewModel.freestyleRecordings = viewModel.recordingStore.loadAll()
                    viewModel.rebuildMergedSongs(keepCurrentSelection: false)
                    viewModel.selectedSong = viewModel.songs.first(where: { $0.id == recording.asSong.id })
                    viewModel.isFreestyleMode = false
                    viewModel.lastSuccessfulSongImportID = recording.id
                    viewModel.recoverableSongTakes.removeAll { $0.id == recordingID }
                    viewModel.scheduleNotice(viewModel.analysisNotice(analysis))
                } catch {
                    if var take = pendingTake {
                        take.duration = max(take.duration, analysis.duration)
                        take.capturedNotes = analysis.notes
                        take.arrangement = analysis.arrangement
                        viewModel.preserveTake(take, message: "Could not save the recorded song: \(error.localizedDescription)")
                    } else {
                        try? FileManager.default.removeItem(at: url)
                        viewModel.scheduleNotice("Could not save the imported song: \(error.localizedDescription)")
                    }
                }

                viewModel.finishSongImport()
            }
        } catch {
            if pendingTake == nil {
                try? FileManager.default.removeItem(at: url)
            }
            DispatchQueue.main.async {
                guard let viewModel,
                      viewModel.activeImportOperationID == operationID,
                      viewModel.importCancellationToken === cancellationToken else { return }
                if let pendingTake {
                    viewModel.preserveTake(pendingTake, message: "Could not analyze the recording: \(error.localizedDescription)")
                } else {
                    viewModel.scheduleNotice("Could not analyze that song: \(error.localizedDescription)")
                }
                viewModel.finishSongImport()
            }
        }
    }

    func retryRecoverableSongTake(id: UUID) {
        guard let take = recoverableSongTake, take.id == id else { return }
        if take.isFreestyle || !take.capturedNotes.isEmpty {
            saveRecoverableSongTake(id: id)
        } else if authorizeSongImport() {
            analyzeRecordedSongFile(take)
        }
    }

    func saveRecoverableSongTake(id: UUID) {
        guard let take = recoverableSongTake, take.id == id else { return }
        guard take.isFreestyle || authorizeSongImport() else { return }
        let recording = makeRecording(from: take)
        guard recording.hasAudioPlayback || !recording.notes.isEmpty else {
            scheduleNotice("The recorded audio file is no longer available.")
            return
        }

        do {
            let previousCount = freestyleRecordings.filter { $0.source.countsTowardImportAllowance }.count
            try recordingStore.save(recording)
            if recording.source.countsTowardImportAllowance {
                successfulSongImports = libraryImportAllowance.recordSuccessfulImport(existingLibrarySongs: previousCount)
                lastSuccessfulSongImportID = recording.id
            } else {
                lastSuccessfulFreestyleRecordingID = recording.id
            }
            recoverableSongTakes.removeAll { $0.id == id }
            freestyleRecordings = recordingStore.loadAll()
            rebuildMergedSongs(keepCurrentSelection: false)
            selectedSong = songs.first(where: { $0.id == recording.asSong.id })
            isFreestyleMode = false
            scheduleNotice("Recording saved to your practice library.")
        } catch {
            scheduleNotice("Could not save recording: \(error.localizedDescription)")
        }
    }

    func discardRecoverableSongTake(id: UUID) {
        guard let take = recoverableSongTake, take.id == id else { return }
        do {
            try discardTake(take)
            scheduleNotice("Recording discarded.")
        } catch {
            scheduleNotice("Could not discard recording: \(error.localizedDescription)")
        }
    }

    private func makeRecording(from take: RecoverableSongTake) -> FreestyleRecording {
        let url = recordingStore.audioURL(forFileName: take.audioFileName)
        let hasAudio = FileManager.default.fileExists(atPath: url.path)
        return FreestyleRecording(
            id: take.id,
            title: take.title,
            createdAt: take.createdAt,
            key: take.key,
            layoutRawValue: take.layoutRawValue,
            audioFileName: hasAudio ? take.audioFileName : nil,
            notes: take.capturedNotes,
            duration: take.duration > 0 ? take.duration : (AudioEngineService.finalizedRecordingDuration(at: url) ?? 0),
            source: take.isFreestyle ? .freestyle : .recordedSong,
            arrangement: take.arrangement
        )
    }

    private func preserveTake(_ pendingTake: RecoverableSongTake, message: String) {
        var take = pendingTake
        take.failureMessage = message
        if let index = recoverableSongTakes.firstIndex(where: { $0.id == take.id }) {
            recoverableSongTakes[index] = take
        } else {
            recoverableSongTakes.append(take)
        }
        do {
            try recordingStore.savePendingTake(take)
        } catch {
            scheduleNotice("Could not update recording recovery: \(error.localizedDescription)")
        }
    }

    private func discardTake(_ take: RecoverableSongTake) throws {
        try recordingStore.discardPendingTake(take)
        recoverableSongTakes.removeAll { $0.id == take.id }
    }

    private func finishSongImport() {
        activeImportOperationID = nil
        activeAnalyzedTakeID = nil
        importCancellationToken = nil
        importProgress = nil
        isImportingSong = false
    }

    private func analysisNotice(_ analysis: ImportedSongAnalysis) -> String {
        if analysis.notes.isEmpty {
            return "Audio saved. No reliable pitches were recovered; try a clearer recording for harmonica guidance."
        }
        return "Added \(analysis.notes.count) playable notes. \(analysis.arrangement.explanation)."
    }

    func cancelSongImport() {
        guard isImportingSong else { return }
        importCancellationToken?.cancel()
        linkImportTask?.cancel()
        libraryExporter?.cancelExport()
        libraryExporter = nil
        linkImportTask = nil
        if let take = recoverableSongTakes.first(where: { $0.id == activeAnalyzedTakeID }) {
            preserveTake(take, message: "Analysis was cancelled. You can retry analysis, keep the audio take, or discard it.")
        }
        finishSongImport()
        scheduleNotice("Song analysis cancelled.")
    }

    func cancelSongRecording() {
        guard let take = finishSongRecording() else { return }
        songRecordingElapsed = 0
        do {
            try discardTake(take)
        } catch {
            preserveTake(take, message: "Could not discard the recording: \(error.localizedDescription)")
        }
    }

    func importSong(fromLink linkText: String) {
        guard !isImportingSong, !isRecordingSong else { return }
        guard authorizeSongImport() else { return }

        let descriptor: SongLinkDescriptor
        do {
            descriptor = try SongLinkDescriptor.parse(linkText)
        } catch {
            songLinkErrorMessage = error.localizedDescription
            return
        }

        let operationID = UUID()
        activeImportOperationID = operationID
        isImportingSong = true
        importProgress = nil
        let layout = selectedLayout
        let key = selectedKey

        linkImportTask = Task { @MainActor [weak self] in
            guard let self else { return }
            do {
                let result = try await SongLinkImportService().resolve(
                    descriptor,
                    layout: layout,
                    key: key
                )
                if Task.isCancelled || self.activeImportOperationID != operationID {
                    if case .downloadedAudio(let tempURL, _) = result {
                        try? FileManager.default.removeItem(at: tempURL)
                    }
                    return
                }
                self.linkImportTask = nil
                switch result {
                case .downloadedAudio(let temporaryURL, let suggestedTitle):
                    self.runLocalFileImport(
                        from: temporaryURL,
                        titleOverride: suggestedTitle,
                        source: .linkedSong,
                        operationID: operationID,
                        isSecurityScoped: false,
                        deleteSourceOnCompletion: true
                    )

                case .transcription(let transcription):
                    try self.saveLinkedTranscription(transcription, layout: layout)
                    self.isImportingSong = false
                    self.activeImportOperationID = nil
                }
            } catch is CancellationError {
                guard self.activeImportOperationID == operationID else { return }
                self.isImportingSong = false
                self.linkImportTask = nil
                self.activeImportOperationID = nil
            } catch let urlError as URLError where urlError.code == .cancelled {
                guard self.activeImportOperationID == operationID else { return }
                self.isImportingSong = false
                self.linkImportTask = nil
                self.activeImportOperationID = nil
            } catch {
                guard self.activeImportOperationID == operationID else { return }
                self.isImportingSong = false
                self.linkImportTask = nil
                self.activeImportOperationID = nil
                self.songLinkErrorMessage = error.localizedDescription
            }
        }
    }

    private func saveLinkedTranscription(
        _ transcription: LinkedSongTranscription,
        layout: HarmonicaLayout
    ) throws {
        let recording = FreestyleRecording(
            id: UUID(),
            title: transcription.title,
            createdAt: Date(),
            key: transcription.key,
            layoutRawValue: layout.rawValue,
            audioFileName: nil,
            notes: transcription.notes,
            duration: transcription.notes.map { ($0.startTime ?? 0) + $0.duration }.max() ?? 0,
            source: .linkedSong,
            arrangement: transcription.arrangement
        )
        let previousCount = freestyleRecordings.filter { $0.source.countsTowardImportAllowance }.count
        try recordingStore.save(recording)
        successfulSongImports = libraryImportAllowance.recordSuccessfulImport(existingLibrarySongs: previousCount)
        freestyleRecordings = recordingStore.loadAll()
        rebuildMergedSongs(keepCurrentSelection: false)
        selectedSong = songs.first(where: { $0.id == recording.asSong.id })
        isFreestyleMode = false
        lastSuccessfulSongImportID = recording.id
        scheduleNotice("Linked song added with \(recording.notes.count) harmonica notes.")
    }

    func removeSelectedFreestyleAudio() throws {
        guard let recording = selectedRecording else { return }
        guard recording.hasAudioPlayback else {
            scheduleNotice("Background audio is already removed.")
            return
        }
        guard !recording.notes.isEmpty else {
            throw FreestyleRecordingStoreError.cannotRemoveAudioWithoutNotes
        }

        if isFreestylePlayingAudio {
            stopSelectedFreestyleAudio()
        }

        defer { reloadFreestyleRecordings() }
        do {
            _ = try recordingStore.removeAudio(id: recording.id)
            scheduleNotice("Background audio removed. Notes are still available for learning mode.")
        } catch FreestyleRecordingStoreError.audioRemovalPending {
            scheduleNotice(FreestyleRecordingStoreError.audioRemovalPending.localizedDescription)
        }
    }

    func advanceNote() {
        guard !currentSongNotes.isEmpty, !isPracticeComplete else { return }
        hitStreak = 0
        hitHoldStartTime = nil
        requiresRearticulationForNote = nil
        if currentNoteIndex + 1 < currentSongNotes.count {
            updateLiveState(PracticeLiveState())
            currentNoteIndex += 1
        } else {
            isPracticeComplete = true
        }
    }

    func startSensitivityCalibration(duration: TimeInterval = 1.5) {
        guard !isCalibratingSensitivity else { return }
        calibrationAmplitudes.removeAll(keepingCapacity: true)
        isCalibratingSensitivity = true
        calibrationTask?.cancel()
        calibrationTask = Task { @MainActor [weak self] in
            do {
                try await Task.sleep(for: .seconds(duration))
            } catch {
                return
            }
            guard let self, self.isCalibratingSensitivity else { return }
            let sorted = self.calibrationAmplitudes.sorted()
            let percentileIndex = min(
                max(0, sorted.count - 1),
                Int(Double(max(0, sorted.count - 1)) * 0.9)
            )
            let noiseFloor = sorted.isEmpty ? 0.005 : sorted[percentileIndex]
            self.sensitivity = min(0.2, max(0.012, noiseFloor * 1.8))
            self.isCalibratingSensitivity = false
            self.calibrationAmplitudes.removeAll(keepingCapacity: true)
            self.scheduleNotice("Microphone sensitivity calibrated to this room.")
        }
    }

    func handleAppDidEnterBackground() {
        if isCalibratingSensitivity {
            calibrationTask?.cancel()
            calibrationTask = nil
            isCalibratingSensitivity = false
            calibrationAmplitudes.removeAll(keepingCapacity: true)
        }
        if isFreestyleRecording {
            do {
                try stopFreestyleRecordingAndSave(selectSavedSong: false, interrupted: true)
            } catch {
                // Take is already preserved in recoverableSongTake.
            }
        }
        if isRecordingSong {
            preserveInterruptedSongTake(message: "Song recording was stopped when leaving the app.")
        }
        if shouldBindAudioService {
            audioService.stop()
            audioService.stopFreestyleAudio()
            notePlaybackService.stop()
            Task {
                await AppAudioSession.deactivate()
            }
        }
    }

    private func handleAudioSessionInterruption() {
        if isFreestyleRecording {
            do {
                try stopFreestyleRecordingAndSave(selectSavedSong: false, interrupted: true)
                scheduleNotice("Freestyle recording saved after audio interruption.")
            } catch {
                scheduleNotice("Freestyle recording interrupted and preserved for recovery.")
            }
        }
        if isRecordingSong {
            preserveInterruptedSongTake(message: "Song recording was interrupted. You can analyze or keep the audio.")
        }
    }

    private func preserveInterruptedSongTake(message: String) {
        guard let take = finishSongRecording() else { return }
        let url = recordingStore.audioURL(forFileName: take.audioFileName)
        guard FileManager.default.fileExists(atPath: url.path) else {
            try? recordingStore.removePendingTake(id: take.id)
            scheduleNotice("Recording stopped before audio was available.")
            return
        }
        preserveTake(take, message: message)
    }

    private func updateLiveState(_ newState: PracticeLiveState) {
        if liveState != newState {
            liveState = newState
        }
    }

    private func rebuildMergedSongs(keepCurrentSelection: Bool) {
        let previousSelectionID = keepCurrentSelection ? selectedSong?.id : nil

        let freestyleSongs = freestyleRecordings.map(\.asSong)
        songs = bundledSongs + freestyleSongs

        var map: [String: FreestyleRecording] = [:]
        for (song, recording) in zip(freestyleSongs, freestyleRecordings) {
            map[song.id] = recording
        }
        recordingBySongId = map

        if let previousSelectionID, let matched = songs.first(where: { $0.id == previousSelectionID }) {
            selectedSong = matched
        } else {
            selectedSong = songs.first
        }
    }

    private func processFreestyleCapture(pitch: NotePitch?, timestamp: Date) {
        guard let pitch, abs(pitch.centsOffset) <= 35 else {
            if freestyleCurrentNote != nil {
                if freestyleInvalidSince == nil {
                    freestyleInvalidSince = timestamp
                }
                if let invalidSince = freestyleInvalidSince,
                   timestamp.timeIntervalSince(invalidSince) >= 0.15 {
                    finalizeFreestyleCurrentEvent(at: invalidSince)
                    freestyleInvalidSince = nil
                }
            }
            return
        }

        let captureLayout = activeFreestyleTake.flatMap { HarmonicaLayout(rawValue: $0.layoutRawValue) } ?? selectedLayout
        guard let hole = captureLayout.hole(for: pitch.fullName) else {
            if freestyleCurrentNote != nil {
                if freestyleInvalidSince == nil {
                    freestyleInvalidSince = timestamp
                }
                if let invalidSince = freestyleInvalidSince,
                   timestamp.timeIntervalSince(invalidSince) >= 0.15 {
                    finalizeFreestyleCurrentEvent(at: invalidSince)
                    freestyleInvalidSince = nil
                }
            }
            return
        }

        freestyleInvalidSince = nil

        if let current = freestyleCurrentNote,
           let currentHole = freestyleCurrentHole,
           current.fullName == pitch.fullName,
           currentHole == hole {
            return
        }

        finalizeFreestyleCurrentEvent(at: timestamp)

        freestyleCurrentNote = pitch
        freestyleCurrentHole = hole
        freestyleCurrentNoteStart = timestamp
    }

    private func finalizeFreestyleCurrentEvent(at timestamp: Date) {
        guard let currentNote = freestyleCurrentNote,
              let currentHole = freestyleCurrentHole,
              let start = freestyleCurrentNoteStart else {
            freestyleCurrentNote = nil
            freestyleCurrentHole = nil
            freestyleCurrentNoteStart = nil
            return
        }

        let rawDuration = max(0, timestamp.timeIntervalSince(start))
        let duration = normalizeDuration(rawDuration)
        let relativeStart = freestyleStartDate.map { max(0, start.timeIntervalSince($0)) }

        let event = HarmonicaNoteEvent(
            note: currentNote.fullName,
            duration: duration,
            hole: holeCode(for: currentHole),
            startTime: relativeStart
        )
        freestyleCapturedEvents.append(event)

        freestyleCurrentNote = nil
        freestyleCurrentHole = nil
        freestyleCurrentNoteStart = nil
    }

    private func normalizeDuration(_ duration: TimeInterval) -> TimeInterval {
        let rounded = (duration / 0.05).rounded() * 0.05
        return max(0.1, rounded)
    }

    private func holeCode(for hole: HarmonicaHole) -> String {
        "\(hole.index)\(hole.airflow == .blow ? "B" : "D")"
    }

    private func resetFreestyleCaptureState() {
        activeFreestyleTake = nil
        freestyleCapturedEvents = []
        freestyleCurrentNote = nil
        freestyleCurrentHole = nil
        freestyleCurrentNoteStart = nil
        freestyleInvalidSince = nil
        freestyleStartDate = nil
    }

    private func scheduleNotice(_ message: String) {
        noticeMessage = message
        noticeTask?.cancel()
        noticeTask = Task { @MainActor [weak self] in
            do {
                try await Task.sleep(for: .seconds(3))
            } catch {
                return
            }
            guard let self else { return }
            self.noticeMessage = nil
        }
    }

    private func bindAudioService() {
        audioService.onAudioInterruption = { [weak self] in
            self?.handleAudioSessionInterruption()
        }

        audioService.$pitchSample
            .sink { [weak self] sample in
                self?.handleFrequency(sample.frequency, amplitude: sample.amplitude, timestamp: Date())
            }
            .store(in: &cancellables)

        audioService.$isRunning
            .removeDuplicates()
            .sink { [weak self] value in
                self?.isAudioRunning = value
            }
            .store(in: &cancellables)

        audioService.$isRecordingFreestyle
            .removeDuplicates()
            .sink { [weak self] value in
                self?.isFreestyleRecording = value
            }
            .store(in: &cancellables)

        audioService.$isPlayingFreestyleAudio
            .removeDuplicates()
            .sink { [weak self] value in
                self?.isFreestylePlayingAudio = value
            }
            .store(in: &cancellables)

        notePlaybackService.$isPlayingReferenceNote
            .removeDuplicates()
            .sink { [weak self] value in
                self?.isReferenceNotePlaying = value
            }
            .store(in: &cancellables)

        notePlaybackService.$isPlayingSequence
            .removeDuplicates()
            .sink { [weak self] value in
                self?.isSynthesizedCoverPlaying = value
            }
            .store(in: &cancellables)
    }
}

private extension String {
    var nilIfEmpty: String? { isEmpty ? nil : self }
}
