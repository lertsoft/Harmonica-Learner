import XCTest
@testable import Harmonica

private final class AudioRemovalFailingFileManager: FileManager, @unchecked Sendable {
    var blockedURL: URL?

    override func removeItem(at url: URL) throws {
        if url == blockedURL {
            throw CocoaError(.fileWriteNoPermission)
        }
        try super.removeItem(at: url)
    }
}

@MainActor
final class FreestyleRecordingStoreTests: XCTestCase {
    private var store: FreestyleRecordingStore!
    private var storeDirectory: URL!

    override func setUp() async throws {
        storeDirectory = FileManager.default.temporaryDirectory
            .appendingPathComponent("FreestyleRecordingStoreTests-\(UUID().uuidString)")
        store = FreestyleRecordingStore(documentsDirectoryURL: storeDirectory)
    }

    override func tearDown() async throws {
        try? FileManager.default.removeItem(at: storeDirectory)
        store = nil
        storeDirectory = nil
        try await super.tearDown()
    }

    func testSaveAndLoadAllSortsByCreatedAtDescending() throws {
        let older = makeRecording(
            id: UUID(uuidString: "AAAAAAAA-AAAA-AAAA-AAAA-AAAAAAAAAAAA")!,
            title: "Older",
            createdAt: Date(timeIntervalSince1970: 100)
        )
        let newer = makeRecording(
            id: UUID(uuidString: "BBBBBBBB-BBBB-BBBB-BBBB-BBBBBBBBBBBB")!,
            title: "Newer",
            createdAt: Date(timeIntervalSince1970: 200)
        )

        try store.save(older)
        try store.save(newer)

        let loaded = store.loadAll()
        XCTAssertEqual(loaded.map(\.title), ["Newer", "Older"])
    }

    func testSaveReplacesExistingRecordingWithSameID() throws {
        let id = UUID(uuidString: "CCCCCCCC-CCCC-CCCC-CCCC-CCCCCCCCCCCC")!
        let first = makeRecording(id: id, title: "First", createdAt: Date(timeIntervalSince1970: 100))
        let updated = makeRecording(id: id, title: "Updated", createdAt: Date(timeIntervalSince1970: 300))

        try store.save(first)
        try store.save(updated)

        let loaded = store.loadAll()
        XCTAssertEqual(loaded.count, 1)
        XCTAssertEqual(loaded.first?.title, "Updated")
    }

    func testDeleteRemovesRecordingAndAudioFile() throws {
        let recording = makeRecording(
            id: UUID(uuidString: "DDDDDDDD-DDDD-DDDD-DDDD-DDDDDDDDDDDD")!,
            audioFileName: "delete-me.m4a"
        )
        try createAudioFile(named: "delete-me.m4a")
        try store.save(recording)

        try store.delete(id: recording.id)

        XCTAssertEqual(store.loadAll(), [])
        let audioURL = store.audioURL(forFileName: "delete-me.m4a")
        XCTAssertFalse(FileManager.default.fileExists(atPath: audioURL.path))
    }

    func testRemoveAudioClearsAudioReferenceAndDeletesFile() throws {
        let recording = makeRecording(
            id: UUID(uuidString: "EEEEEEEE-EEEE-EEEE-EEEE-EEEEEEEEEEEE")!,
            audioFileName: "remove-me.m4a"
        )
        try createAudioFile(named: "remove-me.m4a")
        try store.save(recording)

        let updated = try store.removeAudio(id: recording.id)

        XCTAssertEqual(updated?.id, recording.id)
        XCTAssertNil(updated?.audioFileName)
        let loaded = store.loadAll()
        XCTAssertEqual(loaded.count, 1)
        XCTAssertNil(loaded.first?.audioFileName)
        XCTAssertFalse(FileManager.default.fileExists(atPath: store.audioURL(forFileName: "remove-me.m4a").path))
    }

    func testLoadAllDropsRecordingWhenAudioMissingAndNoNotes() throws {
        let recording = makeRecording(
            id: UUID(uuidString: "FFFFFFFF-FFFF-FFFF-FFFF-FFFFFFFFFFFF")!,
            audioFileName: "missing.m4a",
            notes: []
        )
        try store.save(recording)

        let loaded = store.loadAll()

        XCTAssertEqual(loaded, [])
    }

    func testLoadAllKeepsNotesWhenAudioMissing() throws {
        let recording = makeRecording(
            id: UUID(uuidString: "11111111-1111-1111-1111-111111111111")!,
            audioFileName: "missing-but-keep.m4a",
            notes: [HarmonicaNoteEvent(note: "G5", duration: 0.5, hole: "6B")]
        )
        try store.save(recording)

        let loaded = store.loadAll()

        XCTAssertEqual(loaded.count, 1)
        XCTAssertNil(loaded.first?.audioFileName)
        XCTAssertEqual(loaded.first?.notes.count, 1)
    }

    func testAudioURLForRecordingReturnsNilWhenNoAudioFileName() {
        let nilName = makeRecording(audioFileName: nil)
        let emptyName = makeRecording(audioFileName: "")

        XCTAssertNil(store.audioURL(for: nilName))
        XCTAssertNil(store.audioURL(for: emptyName))
    }

    func testRenamePreservesRecordingDataAndAudioReference() throws {
        let recording = makeRecording(title: "Before", audioFileName: "rename.m4a")
        try createAudioFile(named: "rename.m4a")
        try store.save(recording)

        let renamed = try store.rename(id: recording.id, to: "  My First Song  ")

        XCTAssertEqual(renamed?.title, "My First Song")
        XCTAssertEqual(renamed?.notes, recording.notes)
        XCTAssertEqual(renamed?.audioFileName, recording.audioFileName)
        XCTAssertEqual(store.loadAll().first?.title, "My First Song")
    }

    func testRenameRejectsBlankTitle() throws {
        let recording = makeRecording(title: "Keep Me")
        try store.save(recording)

        let renamed = try store.rename(id: recording.id, to: "   ")

        XCTAssertNil(renamed)
        XCTAssertEqual(store.loadAll().first?.title, "Keep Me")
    }

    func testSaveRefusesToOverwriteCorruptIndex() throws {
        let indexURL = storeDirectory.appendingPathComponent("freestyle_recordings_index.json")
        try FileManager.default.createDirectory(at: storeDirectory, withIntermediateDirectories: true)
        let corruptData = Data("{not valid json".utf8)
        try corruptData.write(to: indexURL)

        let freshStore = FreestyleRecordingStore(documentsDirectoryURL: storeDirectory)
        let recording = makeRecording(title: "New Recording")

        XCTAssertThrowsError(try freshStore.save(recording))
        XCTAssertEqual(try Data(contentsOf: indexURL), corruptData)
    }

    func testTwoStoreInstancesShareCoherentCache() throws {
        let secondStore = FreestyleRecordingStore(documentsDirectoryURL: storeDirectory)
        let first = makeRecording(
            id: UUID(uuidString: "11111111-2222-3333-4444-555555555555")!,
            title: "First",
            createdAt: Date(timeIntervalSince1970: 100)
        )
        let second = makeRecording(
            id: UUID(uuidString: "66666666-7777-8888-9999-000000000000")!,
            title: "Second",
            createdAt: Date(timeIntervalSince1970: 200)
        )

        try store.save(first)
        XCTAssertEqual(secondStore.loadAll().map(\.title), ["First"])

        try secondStore.save(second)
        XCTAssertEqual(store.loadAll().map(\.title), ["Second", "First"])
    }

    func testRemoveAudioRejectsAudioOnlyRecordingWithoutNotes() throws {
        let recording = makeRecording(
            id: UUID(uuidString: "77777777-7777-7777-7777-777777777777")!,
            audioFileName: "audio-only.m4a",
            notes: []
        )
        try createAudioFile(named: "audio-only.m4a")
        try store.save(recording)

        XCTAssertThrowsError(try store.removeAudio(id: recording.id))
        XCTAssertTrue(FileManager.default.fileExists(atPath: store.audioURL(forFileName: "audio-only.m4a").path))
        XCTAssertEqual(store.loadAll().count, 1)
    }

    func testLoadAllDoesNotMutateIndexOnDiskWhenAudioMissing() throws {
        let recording = makeRecording(
            id: UUID(uuidString: "88888888-8888-8888-8888-888888888888")!,
            audioFileName: "gone.m4a",
            notes: [HarmonicaNoteEvent(note: "C5", duration: 0.5, hole: "4B")]
        )
        try store.save(recording)
        let indexURL = storeDirectory.appendingPathComponent("freestyle_recordings_index.json")
        let before = try Data(contentsOf: indexURL)

        let loaded = store.loadAll()

        XCTAssertEqual(loaded.count, 1)
        XCTAssertNil(loaded.first?.audioFileName)
        XCTAssertEqual(try Data(contentsOf: indexURL), before)
    }

    func testFailedAudioRemovalIsRetriedAfterReopeningTheStore() throws {
        let fileManager = AudioRemovalFailingFileManager()
        let store = FreestyleRecordingStore(fileManager: fileManager, documentsDirectoryURL: storeDirectory)
        let recording = makeRecording(audioFileName: "retry.m4a")
        let audioURL = store.audioURL(forFileName: "retry.m4a")
        try createAudioFile(named: "retry.m4a")
        try store.save(recording)

        fileManager.blockedURL = audioURL
        XCTAssertThrowsError(try store.removeAudio(id: recording.id)) { error in
            guard case FreestyleRecordingStoreError.audioRemovalPending = error else {
                return XCTFail("Expected pending audio removal, got \(error)")
            }
        }
        XCTAssertTrue(FileManager.default.fileExists(atPath: audioURL.path))

        let reopenedStore = FreestyleRecordingStore(documentsDirectoryURL: storeDirectory)
        XCTAssertNil(reopenedStore.loadAll().first?.audioFileName)
        XCTAssertEqual(reopenedStore.loadAll().first?.notes, recording.notes)
        XCTAssertFalse(FileManager.default.fileExists(atPath: audioURL.path))
    }

    func testImportCleanupReconcilesAbandonedAndCommittedAudio() throws {
        let abandonedName = "\(UUID().uuidString).caf"
        let savedID = UUID()
        let savedName = "\(savedID.uuidString).caf"
        let markerDirectory = storeDirectory.appendingPathComponent("PendingAudioImports")
        try FileManager.default.createDirectory(at: markerDirectory, withIntermediateDirectories: true)
        for name in [abandonedName, savedName] {
            try createAudioFile(named: name)
            try Data().write(to: markerDirectory.appendingPathComponent(name))
        }
        try store.save(makeRecording(id: savedID, audioFileName: savedName))
        let activeURL = try store.prepareImportedAudio(id: UUID(), fileExtension: "caf")
        try createAudioFile(named: activeURL.lastPathComponent)
        defer { store.finishImportedAudio(at: activeURL) }

        let reopened = FreestyleRecordingStore(documentsDirectoryURL: storeDirectory)
        XCTAssertEqual(reopened.loadAll().map(\.id), [savedID])
        XCTAssertFalse(FileManager.default.fileExists(atPath: store.audioURL(forFileName: abandonedName).path))
        XCTAssertTrue(FileManager.default.fileExists(atPath: store.audioURL(forFileName: savedName).path))
        XCTAssertTrue(FileManager.default.fileExists(atPath: activeURL.path))
        XCTAssertEqual(try FileManager.default.contentsOfDirectory(atPath: markerDirectory.path), [activeURL.lastPathComponent])

        store.finishImportedAudio(at: activeURL)
        XCTAssertFalse(FileManager.default.fileExists(atPath: activeURL.path))
        XCTAssertTrue(try FileManager.default.contentsOfDirectory(atPath: markerDirectory.path).isEmpty)
    }

    func testLegacyArrayMigratesAndLifetimeImportCountSurvivesDeletion() throws {
        let legacy = makeRecording(audioFileName: nil, source: .importedSong)
        let indexURL = storeDirectory.appendingPathComponent("freestyle_recordings_index.json")
        try FileManager.default.createDirectory(at: storeDirectory, withIntermediateDirectories: true)
        let encoder = JSONEncoder()
        encoder.dateEncodingStrategy = .iso8601
        try encoder.encode([legacy]).write(to: indexURL)

        XCTAssertEqual(try store.successfulImportCount(), 1)
        let next = makeRecording(audioFileName: nil, source: .linkedSong)
        XCTAssertEqual(try store.save(next, importCountFloor: 5), 6)
        XCTAssertEqual(try store.save(next), 6)
        try store.delete(id: next.id)

        let reopened = FreestyleRecordingStore(documentsDirectoryURL: storeDirectory)
        XCTAssertEqual(try reopened.successfulImportCount(), 6)
        XCTAssertEqual(try reopened.loadAllStrict().map(\.id), [legacy.id])
    }

    func testDeletingSavedRecordingAlsoClearsLeftoverRecoveryManifest() throws {
        let id = UUID()
        let recording = makeRecording(id: id, audioFileName: nil, source: .recordedSong)
        try store.save(recording)
        try store.savePendingTake(RecoverableSongTake(
            id: id, title: recording.title, createdAt: recording.createdAt, audioFileName: "\(id.uuidString).m4a",
            key: recording.key, layoutRawValue: recording.layoutRawValue, isFreestyle: false,
            capturedNotes: recording.notes
        ))

        try store.delete(id: id)

        XCTAssertTrue(store.loadPendingTakes().isEmpty)
        XCTAssertEqual(try store.successfulImportCount(), 1)
    }

    func testUncommittedNotesOnlyRemovalMarkerPreservesPendingAudio() throws {
        let id = UUID()
        let audioFileName = "\(id.uuidString).m4a"
        let audioURL = store.audioURL(forFileName: audioFileName)
        let notes = [HarmonicaNoteEvent(note: "C5", duration: 0.5, hole: "4B")]
        let take = RecoverableSongTake(
            id: id,
            title: "Uncommitted Take",
            createdAt: Date(),
            audioFileName: audioFileName,
            key: "C",
            layoutRawValue: HarmonicaLayout.diatonicC.rawValue,
            isFreestyle: true,
            capturedNotes: notes
        )
        try createAudioFile(named: audioFileName)
        try store.savePendingTake(take)

        // Simulate a crash after writing the removal marker but before the index commit.
        let markerDirectory = storeDirectory.appendingPathComponent("PendingAudioRemovals", isDirectory: true)
        try FileManager.default.createDirectory(at: markerDirectory, withIntermediateDirectories: true)
        let markerURL = markerDirectory.appendingPathComponent(id.uuidString)
        let payload = #"{"fileName":"\#(audioFileName)","requiredCommittedRecordingID":"\#(id.uuidString)"}"#
        try Data(payload.utf8).write(to: markerURL)

        let reopened = FreestyleRecordingStore(documentsDirectoryURL: storeDirectory)
        XCTAssertTrue(reopened.loadAll().isEmpty)
        XCTAssertTrue(FileManager.default.fileExists(atPath: audioURL.path))
        XCTAssertFalse(FileManager.default.fileExists(atPath: markerURL.path))
        XCTAssertEqual(reopened.loadPendingTakes().map(\.id), [id])

        // Once the notes-only row actually commits, deferred cleanup should delete the audio.
        let failingFM = AudioRemovalFailingFileManager()
        failingFM.blockedURL = audioURL
        let failingStore = FreestyleRecordingStore(fileManager: failingFM, documentsDirectoryURL: storeDirectory)
        let notesOnly = makeRecording(id: id, title: take.title, audioFileName: nil, notes: notes)
        try failingStore.save(notesOnly, discardingAudioFrom: take)
        XCTAssertTrue(FileManager.default.fileExists(atPath: audioURL.path))

        let afterCommit = FreestyleRecordingStore(documentsDirectoryURL: storeDirectory)
        XCTAssertEqual(afterCommit.loadAll().map(\.id), [id])
        XCTAssertFalse(FileManager.default.fileExists(atPath: audioURL.path))
    }

    private func makeRecording(
        id: UUID = UUID(),
        title: String = "Session",
        createdAt: Date = Date(),
        key: String = "C",
        layoutRawValue: String = HarmonicaLayout.diatonicC.rawValue,
        audioFileName: String? = "clip.m4a",
        notes: [HarmonicaNoteEvent] = [HarmonicaNoteEvent(note: "C5", duration: 0.5, hole: "4B")],
        duration: TimeInterval = 2,
        source: RecordingSource = .freestyle
    ) -> FreestyleRecording {
        FreestyleRecording(
            id: id,
            title: title,
            createdAt: createdAt,
            key: key,
            layoutRawValue: layoutRawValue,
            audioFileName: audioFileName,
            notes: notes,
            duration: duration,
            source: source
        )
    }

    private func createAudioFile(named fileName: String) throws {
        let url = store.audioURL(forFileName: fileName)
        try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        try Data("audio".utf8).write(to: url)
    }
}
