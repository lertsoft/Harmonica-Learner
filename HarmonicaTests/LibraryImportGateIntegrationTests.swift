import AVFoundation
import Combine
import XCTest
@testable import Harmonica

final class LibraryImportGateIntegrationTests: XCTestCase {
    @MainActor
    func testMixedImportsShareFiveSongAllowanceAndUnlockSixth() async throws {
        let suite = "LibraryImportGateIntegrationTests.\(UUID().uuidString)"
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        let audioURL = try makeToneFile()
        defer {
            defaults.removePersistentDomain(forName: suite)
            try? FileManager.default.removeItem(at: directory)
            try? FileManager.default.removeItem(at: audioURL)
        }

        let store = FreestyleRecordingStore(documentsDirectoryURL: directory)
        let allowance = LibraryImportAllowance(defaults: defaults)
        let model = PracticeViewModel(
            recordingStore: store,
            libraryImportAllowance: allowance,
            enableAudioBindings: false
        )

        for count in 1...LibraryImportAllowance.freeSongCount {
            let saved = expectation(description: "Saved library song \(count)")
            let observation = model.$successfulSongImports
                .filter { $0 == count }
                .first()
                .sink { _ in saved.fulfill() }
            model.importSong(from: audioURL, titleOverride: "Song \(count)", source: count.isMultiple(of: 2) ? .musicLibrary : .importedSong)
            await fulfillment(of: [saved], timeout: 10)
            observation.cancel()
        }

        XCTAssertEqual(store.loadAll().count, 5)
        XCTAssertFalse(model.requiresImportUnlock, "The fifth import must remain usable")
        XCTAssertNotNil(model.selectedSong)
        model.importSong(from: audioURL, titleOverride: "Blocked", source: .importedSong)
        XCTAssertTrue(model.requiresImportUnlock)
        model.requiresImportUnlock = false
        model.importSong(fromLink: "https://example.com/song.mp3")
        XCTAssertTrue(model.requiresImportUnlock)
        XCTAssertFalse(model.isImportingSong)
        model.requiresImportUnlock = false
        try await model.startSongRecording(title: "Blocked recording")
        XCTAssertTrue(model.requiresImportUnlock)
        XCTAssertFalse(model.isRecordingSong)
        XCTAssertEqual(store.loadAll().count, 5)
        XCTAssertEqual(model.successfulSongImports, 5)

        // Deleting an import and relaunching cannot reset the free allowance.
        try model.deleteSelectedRecording()
        let relaunched = PracticeViewModel(recordingStore: store, libraryImportAllowance: allowance, enableAudioBindings: false)
        XCTAssertEqual(relaunched.successfulSongImports, 5)
        XCTAssertFalse(relaunched.authorizeSongImport())

        model.hasFullAccess = true
        let unlocked = expectation(description: "Saved song after purchase")
        let observation = model.$successfulSongImports
            .filter { $0 == 6 }
            .first()
            .sink { _ in unlocked.fulfill() }
        model.importSong(from: audioURL, titleOverride: "Unlocked", source: .musicLibrary)
        await fulfillment(of: [unlocked], timeout: 10)
        observation.cancel()
        XCTAssertEqual(store.loadAll().count, 5)
    }

    @MainActor
    func testTwoRunningImportsCannotBothUseTheLastFreeSlot() async throws {
        let suite = "SharedImportGate.\(UUID().uuidString)"
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        let source = try makeToneFile()
        defer {
            defaults.removePersistentDomain(forName: suite)
            try? FileManager.default.removeItem(at: directory)
            try? FileManager.default.removeItem(at: source)
        }
        defaults.set(4, forKey: LibraryImportAllowance.storageKey)
        let store = FreestyleRecordingStore(documentsDirectoryURL: directory)
        let allowance = LibraryImportAllowance(defaults: defaults)
        let first = PracticeViewModel(recordingStore: store, libraryImportAllowance: allowance, enableAudioBindings: false)
        let second = PracticeViewModel(recordingStore: store, libraryImportAllowance: allowance, enableAudioBindings: false)
        let firstFinished = expectation(description: "First import settled")
        let secondFinished = expectation(description: "Second import settled")
        let firstObservation = first.$isImportingSong.dropFirst().filter { !$0 }.first().sink { _ in firstFinished.fulfill() }
        let secondObservation = second.$isImportingSong.dropFirst().filter { !$0 }.first().sink { _ in secondFinished.fulfill() }
        defer {
            firstObservation.cancel()
            secondObservation.cancel()
        }

        first.importSong(from: source)
        second.importSong(from: source)
        XCTAssertTrue(first.isImportingSong)
        XCTAssertTrue(second.isImportingSong)
        await fulfillment(of: [firstFinished, secondFinished], timeout: 10)

        XCTAssertEqual(try store.successfulImportCount(), 5)
        XCTAssertEqual(store.loadAll().count, 1)
        XCTAssertNotEqual(first.requiresImportUnlock, second.requiresImportUnlock)
        let audioDirectory = store.audioURL(forFileName: "unused").deletingLastPathComponent()
        XCTAssertEqual(try FileManager.default.contentsOfDirectory(atPath: audioDirectory.path).count, 1)
    }

    private func makeToneFile() throws -> URL {
        let url = FileManager.default.temporaryDirectory.appendingPathComponent("library-gate-\(UUID().uuidString).caf")
        let sampleRate = 44_100.0
        let frameCount = AVAudioFrameCount(sampleRate * 0.25)
        let format = try XCTUnwrap(AVAudioFormat(standardFormatWithSampleRate: sampleRate, channels: 1))
        let buffer = try XCTUnwrap(AVAudioPCMBuffer(pcmFormat: format, frameCapacity: frameCount))
        let samples = try XCTUnwrap(buffer.floatChannelData?[0])
        buffer.frameLength = frameCount
        for frame in 0..<Int(frameCount) {
            samples[frame] = Float(sin(2 * .pi * 523.251 * Double(frame) / sampleRate) * 0.4)
        }
        let file = try AVAudioFile(forWriting: url, settings: format.settings)
        try file.write(from: buffer)
        return url
    }
}
