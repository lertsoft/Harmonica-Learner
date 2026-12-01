#if DEBUG
import Foundation
import AVFoundation

enum UITestFixtures {
    static var observesReviewRequests: Bool {
        ProcessInfo.processInfo.arguments.contains("-ui-test-observe-review-requests")
    }

    static func seedIfRequested() {
        let arguments = ProcessInfo.processInfo.arguments
        if arguments.contains("-ui-test-reset-review-prompts") {
            let defaults = UserDefaults.standard
            defaults.removeObject(forKey: AppStorageKeys.reviewPromptedVersion)
        }

        if arguments.contains("-ui-test-seed-screen-fit-song") {
            seedScreenFitSong()
        }

        guard arguments.contains("-ui-test-seed-recording") else { return }
        let id = UUID(uuidString: "84781077-38A0-43E9-B6FA-388D1648D277")!
        let store = FreestyleRecordingStore.shared
        guard !store.loadAll().contains(where: { $0.id == id }) else { return }
        let recording = FreestyleRecording(
            id: id,
            title: "UI Test Session",
            createdAt: Date(timeIntervalSince1970: 1_700_000_000),
            key: "C",
            layoutRawValue: HarmonicaLayout.diatonicC.rawValue,
            audioFileName: nil,
            notes: [
                HarmonicaNoteEvent(note: "C5", duration: 0.5, hole: "4B"),
                HarmonicaNoteEvent(note: "D5", duration: 0.5, hole: "4D")
            ],
            duration: 1
        )
        _ = try? store.save(recording)
    }

    /// Matches the dense imported-song screen without depending on audio analysis.
    private static func seedScreenFitSong() {
        let id = UUID(uuidString: "DB6AE055-4365-4478-A155-D1108A3AA565")!
        let recording = FreestyleRecording(
            id: id,
            title: "songs for women",
            createdAt: Date(timeIntervalSince1970: 1_700_000_000),
            key: "C",
            layoutRawValue: HarmonicaLayout.diatonicC.rawValue,
            audioFileName: nil,
            notes: (0..<1_405).map { index in
                HarmonicaNoteEvent(
                    note: index.isMultiple(of: 2) ? "C4" : "D4",
                    duration: 0.5,
                    hole: index.isMultiple(of: 2) ? "1B" : "1D",
                    sourceNotes: ["D#2", "G#2"]
                )
            },
            duration: 702.5,
            source: .importedSong,
            arrangement: HarmonicaArrangementSummary(
                transpositionSemitones: -5, detectedChordCount: 412, octaveShift: 2
            )
        )
        _ = try? FreestyleRecordingStore.shared.save(recording)
        UserDefaults.standard.set(recording.asSong.id, forKey: AppStorageKeys.selectedSongID)
    }

    /// Exercises the real local audio import path, not preconstructed tablature.
    static func importChordIfRequested(into model: PracticeViewModel) {
        guard ProcessInfo.processInfo.arguments.contains("-ui-test-import-chord") else { return }
        let title = "UI Chord Arrangement"
        // A rerun imports afresh so changes to the analyzer are exercised.
        let store = FreestyleRecordingStore.shared
        for existing in store.loadAll() where existing.title == title { try? store.delete(id: existing.id) }
        let url = FileManager.default.temporaryDirectory.appendingPathComponent("chord-journey-\(UUID()).caf")
        do {
            let rate = 44_100.0
            let format = AVAudioFormat(standardFormatWithSampleRate: rate, channels: 1)!
            let frames = AVAudioFrameCount(rate * 6)
            let buffer = AVAudioPCMBuffer(pcmFormat: format, frameCapacity: frames)!
            buffer.frameLength = frames
            for frame in 0..<Int(frames) {
                let time = Double(frame) / rate
                let frequencies: [Double] = [523.251, 659.255, 783.991]
                var value = 0.0
                for frequency in frequencies { value += 0.2 * sin(2 * Double.pi * frequency * time) }
                buffer.floatChannelData![0][frame] = Float(value)
            }
            let file = try AVAudioFile(forWriting: url, settings: format.settings)
            try file.write(from: buffer)
        } catch {
            try? FileManager.default.removeItem(at: url)
            return
        }
        model.importSong(from: url, titleOverride: title, deleteSourceOnCompletion: true)
    }

}
#endif
