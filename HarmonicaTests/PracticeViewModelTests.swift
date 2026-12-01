import AVFoundation
import XCTest
@testable import Harmonica

@MainActor
final class PracticeViewModelTests: XCTestCase {
    private var store: FreestyleRecordingStore!
    private var storeDirectory: URL!

    override func setUp() async throws {
        storeDirectory = FileManager.default.temporaryDirectory
            .appendingPathComponent("PracticeViewModelTests-\(UUID().uuidString)")
        store = FreestyleRecordingStore(documentsDirectoryURL: storeDirectory)
    }

    override func tearDown() async throws {
        try? FileManager.default.removeItem(at: storeDirectory)
        store = nil
        storeDirectory = nil
        try await super.tearDown()
    }

    func testHandleFrequencyWithoutSignalResetsDetectedPitchAndMatchState() {
        let viewModel = makeViewModelWithSong(["A4"])
        viewModel.handleFrequency(440, amplitude: 0.2)
        XCTAssertNotNil(viewModel.detectedPitch)

        viewModel.handleFrequency(10, amplitude: 0)

        XCTAssertNil(viewModel.detectedPitch)
        XCTAssertEqual(viewModel.matchState, .idle)
    }

    func testValidFrequencyBelowSensitivityIsIgnored() {
        let viewModel = makeViewModelWithSong(["A4"])
        viewModel.sensitivity = 0.05

        viewModel.handleFrequency(440, amplitude: 0.01)

        XCTAssertNil(viewModel.detectedPitch)
        XCTAssertEqual(viewModel.matchState, .idle)
    }

    func testHandleFrequencyAdvancesAfterThreeHundredMillisecondsOfHits() {
        let viewModel = makeViewModelWithSong(["A4", "B4"])

        for _ in 0..<5 {
            viewModel.handleFrequency(440, amplitude: 0.2)
        }
        XCTAssertEqual(viewModel.currentNoteIndex, 0)

        viewModel.handleFrequency(440, amplitude: 0.2)

        XCTAssertEqual(viewModel.currentNoteIndex, 1)
        XCTAssertEqual(viewModel.matchState, .idle)
        XCTAssertNil(viewModel.detectedPitch)
    }

    func testFinalSustainedHitCompletesPractice() {
        let viewModel = makeViewModelWithSong(["A4"])

        for _ in 0..<6 {
            viewModel.handleFrequency(440, amplitude: 0.2)
        }

        XCTAssertTrue(viewModel.isPracticeComplete)
        XCTAssertEqual(viewModel.currentNoteIndex, 0)
        XCTAssertEqual(viewModel.matchState, .hit)

        for _ in 0..<12 {
            viewModel.handleFrequency(440, amplitude: 0.2)
        }
        XCTAssertEqual(viewModel.acceptedNoteCount, 1)
    }

    func testRestartClearsCompletedPractice() {
        let viewModel = makeViewModelWithSong(["A4"])
        for _ in 0..<6 {
            viewModel.handleFrequency(440, amplitude: 0.2)
        }

        viewModel.startNewAttempt()

        XCTAssertFalse(viewModel.isPracticeComplete)
        XCTAssertEqual(viewModel.currentNoteIndex, 0)
        XCTAssertEqual(viewModel.matchState, .idle)
    }

    func testMissResetsSustainedHitWindow() {
        let viewModel = makeViewModelWithSong(["A4", "B4"])

        for _ in 0..<5 {
            viewModel.handleFrequency(440, amplitude: 0.2)
        }
        viewModel.handleFrequency(523.251, amplitude: 0.2)

        for _ in 0..<5 {
            viewModel.handleFrequency(440, amplitude: 0.2)
        }
        XCTAssertEqual(viewModel.currentNoteIndex, 0)

        viewModel.handleFrequency(440, amplitude: 0.2)
        XCTAssertEqual(viewModel.currentNoteIndex, 1)
    }

    func testFreestyleModeSkipsNoteMatchingProgress() {
        let viewModel = makeViewModelWithSong(["A4", "B4"])
        viewModel.enterFreestyleMode()

        viewModel.handleFrequency(440, amplitude: 0.2)
        viewModel.handleFrequency(440, amplitude: 0.2)
        viewModel.handleFrequency(440, amplitude: 0.2)

        XCTAssertEqual(viewModel.currentNoteIndex, 0)
        XCTAssertEqual(viewModel.matchState, .idle)
    }

    func testSelectingSameSongPreservesProgress() throws {
        let viewModel = makeViewModelWithSong(["A4", "B4"])
        let song = try XCTUnwrap(viewModel.selectedSong)

        viewModel.currentNoteIndex = 1
        viewModel.matchState = .hit
        try viewModel.selectSongForGuidedPractice(song)

        XCTAssertEqual(viewModel.currentNoteIndex, 1)
        XCTAssertEqual(viewModel.matchState, .hit)
    }

    func testSwitchingToShorterSongResetsProgressAtSelection() throws {
        let viewModel = makeViewModelWithSong(Array(repeating: "A4", count: 12))
        viewModel.currentNoteIndex = 10
        let shortSong = makeSong(title: "Short", notes: ["C5"])

        try viewModel.selectSongForGuidedPractice(shortSong)

        XCTAssertEqual(viewModel.selectedSong, shortSong)
        XCTAssertEqual(viewModel.currentNoteIndex, 0)
        XCTAssertEqual(viewModel.currentTargetNote, "C5")
    }

    func testRepeatedIdenticalNotesRequireRearticulation() {
        let viewModel = makeViewModelWithSong(["C5", "C5"])
        let c5 = NoteMapper.frequency(for: "C5")!
        let start = Date(timeIntervalSince1970: 1_000)

        viewModel.handleFrequency(c5, amplitude: 0.2, timestamp: start)
        viewModel.handleFrequency(c5, amplitude: 0.2, timestamp: start.addingTimeInterval(0.26))
        XCTAssertEqual(viewModel.currentNoteIndex, 1)
        XCTAssertEqual(viewModel.acceptedNoteCount, 1)
        XCTAssertFalse(viewModel.isPracticeComplete)

        // Holding the same pitch continuously without a release/re-articulation does not complete the second C5.
        viewModel.handleFrequency(c5, amplitude: 0.2, timestamp: start.addingTimeInterval(0.60))
        viewModel.handleFrequency(c5, amplitude: 0.2, timestamp: start.addingTimeInterval(0.90))
        XCTAssertFalse(viewModel.isPracticeComplete)

        // Brief silence clears re-articulation gate.
        viewModel.handleFrequency(0, amplitude: 0, timestamp: start.addingTimeInterval(0.95))

        viewModel.handleFrequency(c5, amplitude: 0.2, timestamp: start.addingTimeInterval(1.00))
        viewModel.handleFrequency(c5, amplitude: 0.2, timestamp: start.addingTimeInterval(1.26))
        XCTAssertTrue(viewModel.isPracticeComplete)
        XCTAssertEqual(viewModel.acceptedNoteCount, 2)
    }

    func testRenameAndDeleteNonSelectedRecordingPreserveSelection() throws {
        let first = FreestyleRecording(
            id: UUID(uuidString: "AAAAAAAA-1111-1111-1111-111111111111")!,
            title: "First",
            createdAt: Date(timeIntervalSince1970: 100),
            key: "C",
            layoutRawValue: HarmonicaLayout.diatonicC.rawValue,
            audioFileName: nil,
            notes: [HarmonicaNoteEvent(note: "C5", duration: 0.5, hole: "4B")],
            duration: 0.5
        )
        let second = FreestyleRecording(
            id: UUID(uuidString: "BBBBBBBB-2222-2222-2222-222222222222")!,
            title: "Second",
            createdAt: Date(timeIntervalSince1970: 200),
            key: "C",
            layoutRawValue: HarmonicaLayout.diatonicC.rawValue,
            audioFileName: nil,
            notes: [HarmonicaNoteEvent(note: "D5", duration: 0.5, hole: "4D")],
            duration: 0.5
        )
        try store.save(first)
        try store.save(second)

        let viewModel = PracticeViewModel(recordingStore: store, enableAudioBindings: false)
        try viewModel.selectSongForGuidedPractice(first.asSong)
        viewModel.currentNoteIndex = 0
        viewModel.enterFreestyleMode()

        try viewModel.renameRecording(id: second.id, to: "Second Renamed")
        XCTAssertEqual(viewModel.selectedSong?.id, first.asSong.id)
        XCTAssertTrue(viewModel.isFreestyleMode)

        try viewModel.deleteRecording(id: second.id)
        XCTAssertEqual(viewModel.selectedSong?.id, first.asSong.id)
        XCTAssertTrue(viewModel.isFreestyleMode)
    }

    func testPendingTakesSurviveRelaunchAndCanBeResolvedIndependently() throws {
        let recordingID = UUID()
        let discardedID = UUID()
        let now = Date()
        let first = RecoverableSongTake(
            id: recordingID,
            title: "Interrupted Take",
            createdAt: now,
            audioFileName: "\(recordingID.uuidString).m4a",
            duration: 3,
            key: "C",
            layoutRawValue: HarmonicaLayout.diatonicC.rawValue,
            isFreestyle: false
        )
        let second = RecoverableSongTake(
            id: discardedID,
            title: "Discard Me",
            createdAt: now.addingTimeInterval(2),
            audioFileName: "\(discardedID.uuidString).m4a",
            duration: 2,
            key: "C",
            layoutRawValue: HarmonicaLayout.diatonicC.rawValue,
            isFreestyle: false
        )
        for take in [first, second] {
            let audioURL = store.audioURL(forFileName: take.audioFileName)
            try FileManager.default.createDirectory(at: audioURL.deletingLastPathComponent(), withIntermediateDirectories: true)
            try writeAudioFixture(to: audioURL)
            try store.savePendingTake(take)
        }

        let suite = "RecoverableTakeTests.\(UUID().uuidString)"
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }

        let reopenedStore = FreestyleRecordingStore(documentsDirectoryURL: storeDirectory)
        let viewModel = PracticeViewModel(
            recordingStore: reopenedStore,
            libraryImportAllowance: LibraryImportAllowance(defaults: defaults),
            enableAudioBindings: false
        )
        XCTAssertEqual(viewModel.recoverableSongTakes.map(\.id), [first.id, second.id])

        viewModel.saveRecoverableSongTake(id: first.id)
        XCTAssertEqual(viewModel.recoverableSongTake?.id, second.id)
        XCTAssertEqual(store.loadAll().first?.id, first.id)
        XCTAssertTrue(FileManager.default.fileExists(atPath: store.audioURL(forFileName: first.audioFileName).path))

        viewModel.discardRecoverableSongTake(id: second.id)
        XCTAssertNil(viewModel.recoverableSongTake)
        XCTAssertTrue(reopenedStore.loadPendingTakes().isEmpty)
        XCTAssertFalse(FileManager.default.fileExists(atPath: store.audioURL(forFileName: second.audioFileName).path))
        XCTAssertEqual(viewModel.successfulSongImports, 1)
    }

    func testCancellingAnalysisKeepsTheTakeAvailableImmediately() throws {
        let id = UUID()
        let take = RecoverableSongTake(
            id: id,
            title: "Retry Me",
            createdAt: Date(),
            audioFileName: "\(id.uuidString).m4a",
            duration: 2,
            key: "C",
            layoutRawValue: HarmonicaLayout.diatonicC.rawValue,
            isFreestyle: false
        )
        let url = store.audioURL(forFileName: take.audioFileName)
        try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        try Data("audio".utf8).write(to: url)
        try store.savePendingTake(take)

        let suite = "CancelledTakeTests.\(UUID().uuidString)"
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        let viewModel = PracticeViewModel(
            recordingStore: store,
            libraryImportAllowance: LibraryImportAllowance(defaults: defaults),
            enableAudioBindings: false
        )

        viewModel.retryRecoverableSongTake(id: id)
        XCTAssertTrue(viewModel.isImportingSong)
        XCTAssertNil(viewModel.recoverableSongTake)
        viewModel.cancelSongImport()

        XCTAssertFalse(viewModel.isImportingSong)
        XCTAssertEqual(viewModel.recoverableSongTake?.id, id)
        XCTAssertEqual(store.loadPendingTakes().map(\.id), [id])
        XCTAssertTrue(FileManager.default.fileExists(atPath: url.path))
        XCTAssertEqual(viewModel.successfulSongImports, 0)
    }

    func testCorruptRecoveredAudioRequiresNotesToSave() throws {
        let id = UUID()
        let audioFileName = "\(id.uuidString).m4a"
        let audioURL = store.audioURL(forFileName: audioFileName)
        let defaults = try XCTUnwrap(UserDefaults(suiteName: "RecoveredAudio.\(id.uuidString)"))
        defer { defaults.removePersistentDomain(forName: "RecoveredAudio.\(id.uuidString)") }
        var take = RecoverableSongTake(
            id: id, title: "Corrupt audio", createdAt: Date(), audioFileName: audioFileName,
            key: "C", layoutRawValue: HarmonicaLayout.diatonicC.rawValue, isFreestyle: false
        )
        try FileManager.default.createDirectory(at: audioURL.deletingLastPathComponent(), withIntermediateDirectories: true)
        try Data("invalid container".utf8).write(to: audioURL)
        try store.savePendingTake(take)

        let allowance = LibraryImportAllowance(defaults: defaults)
        let model = PracticeViewModel(recordingStore: store, libraryImportAllowance: allowance, enableAudioBindings: false)
        model.saveRecoverableSongTake(id: id)
        XCTAssertTrue(try store.loadAllStrict().isEmpty)
        XCTAssertEqual(model.recoverableSongTake?.id, id)
        XCTAssertEqual(model.successfulSongImports, 0)

        take.capturedNotes = [HarmonicaNoteEvent(note: "C5", duration: 0.5, hole: "4B")]
        try store.savePendingTake(take)
        let reopened = PracticeViewModel(recordingStore: store, libraryImportAllowance: allowance, enableAudioBindings: false)
        reopened.saveRecoverableSongTake(id: id)
        let saved = try XCTUnwrap(store.loadAll().first)
        XCTAssertNil(saved.audioFileName)
        XCTAssertEqual(saved.notes, take.capturedNotes)
        XCTAssertFalse(FileManager.default.fileExists(atPath: audioURL.path))
        XCTAssertTrue(store.loadPendingTakes().isEmpty)
        XCTAssertEqual(reopened.successfulSongImports, 1)
        XCTAssertEqual(
            reopened.noticeMessage,
            "Saved captured notes to your practice library. The original audio could not be opened and was discarded."
        )
    }

    private func writeAudioFixture(to url: URL) throws {
        let format = try XCTUnwrap(AVAudioFormat(standardFormatWithSampleRate: 44_100, channels: 1))
        let buffer = try XCTUnwrap(AVAudioPCMBuffer(pcmFormat: format, frameCapacity: 4_410))
        buffer.frameLength = buffer.frameCapacity
        let channel = try XCTUnwrap(buffer.floatChannelData?[0])
        for frame in 0..<Int(buffer.frameLength) { channel[frame] = 0 }
        let settings: [String: Any] = [
            AVFormatIDKey: kAudioFormatMPEG4AAC,
            AVSampleRateKey: format.sampleRate,
            AVNumberOfChannelsKey: 1
        ]
        let file = try AVAudioFile(forWriting: url, settings: settings)
        try file.write(from: buffer)
    }

    private func makeViewModelWithSong(_ notes: [String]) -> PracticeViewModel {
        let viewModel = PracticeViewModel(recordingStore: store, enableAudioBindings: false)
        let song = makeSong(title: "Test Song", notes: notes)
        viewModel.songs = [song]
        viewModel.restoreSavedSongSelection(song)
        return viewModel
    }

    private func makeSong(title: String, notes: [String]) -> HarmonicaSong {
        let mappedNotes = notes.enumerated().map { index, note in
            HarmonicaNoteEvent(note: note, duration: 0.5 + Double(index) * 0.1, hole: "4B")
        }
        return HarmonicaSong(songTitle: title, bpm: 90, key: "C", notes: mappedNotes)
    }
}
