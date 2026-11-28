import Foundation

enum FreestyleRecordingStoreError: LocalizedError {
    case unableToCreateStorage
    case unreadableIndex(Error)
    case cannotRemoveAudioWithoutNotes
    case audioRemovalPending

    var errorDescription: String? {
        switch self {
        case .unableToCreateStorage:
            return "Unable to create local freestyle recording storage."
        case .unreadableIndex:
            return "Unable to read your saved practice library without risking existing songs."
        case .cannotRemoveAudioWithoutNotes:
            return "Audio-only recordings have no captured notes. Delete the recording instead."
        case .audioRemovalPending:
            return "The library was updated. Harmonica will retry deleting the audio file automatically."
        }
    }
}

final class FreestyleRecordingStore {
    static let shared = FreestyleRecordingStore()
    private static var sharedCaches: [URL: [FreestyleRecording]] = [:]

    private let fileManager: FileManager
    private let encoder: JSONEncoder
    private let decoder: JSONDecoder
    private let documentsDirectoryOverride: URL?

    init(fileManager: FileManager = .default, documentsDirectoryURL: URL? = nil) {
        self.fileManager = fileManager
        self.documentsDirectoryOverride = documentsDirectoryURL
        self.encoder = JSONEncoder()
        self.decoder = JSONDecoder()
        self.encoder.outputFormatting = [.sortedKeys]
        self.encoder.dateEncodingStrategy = .iso8601
        self.decoder.dateDecodingStrategy = .iso8601
    }

    nonisolated deinit {}

    /// Strictly reads the persisted library index without mutating disk.
    /// Throws if the index exists but cannot be read or decoded so callers
    /// never overwrite existing recordings with an empty array.
    func loadAllStrict() throws -> [FreestyleRecording] {
        try ensureStorageDirectories()
        let cacheKey = indexURL.standardizedFileURL
        if let cached = Self.sharedCaches[cacheKey] {
            return cached
        }
        guard fileManager.fileExists(atPath: indexURL.path) else {
            Self.sharedCaches[cacheKey] = []
            return []
        }
        do {
            let data = try Data(contentsOf: indexURL)
            let decoded = try decoder.decode([FreestyleRecording].self, from: data)
            Self.sharedCaches[cacheKey] = decoded
            return decoded
        } catch {
            throw FreestyleRecordingStoreError.unreadableIndex(error)
        }
    }

    func loadAll() -> [FreestyleRecording] {
        do {
            let decoded = try loadAllStrict()
            retryAudioRemovals(referencedBy: decoded)
            var normalized: [FreestyleRecording] = []
            normalized.reserveCapacity(decoded.count)

            for recording in decoded {
                if let audioURL = audioURL(for: recording), fileManager.fileExists(atPath: audioURL.path) {
                    normalized.append(recording)
                    continue
                }

                let withoutAudio = FreestyleRecording(
                    id: recording.id,
                    title: recording.title,
                    createdAt: recording.createdAt,
                    key: recording.key,
                    layoutRawValue: recording.layoutRawValue,
                    audioFileName: nil,
                    notes: recording.notes,
                    duration: recording.duration,
                    source: recording.source,
                    arrangement: recording.arrangement
                )

                if !withoutAudio.notes.isEmpty {
                    normalized.append(withoutAudio)
                }
            }

            return normalized.sorted { $0.createdAt > $1.createdAt }
        } catch {
            return []
        }
    }

    func save(_ recording: FreestyleRecording) throws {
        try ensureStorageDirectories()
        var all = try loadAllStrict().filter { $0.id != recording.id }
        all.append(recording)
        try writeIndex(all.sorted { $0.createdAt > $1.createdAt })
        try? removePendingTake(id: recording.id)
    }

    func delete(id: UUID) throws {
        try ensureStorageDirectories()
        var all = try loadAllStrict()
        guard let index = all.firstIndex(where: { $0.id == id }) else { return }
        let recording = all.remove(at: index)
        try writeIndex(all, removingAudioFrom: recording)
    }

    @discardableResult
    func rename(id: UUID, to proposedTitle: String) throws -> FreestyleRecording? {
        try ensureStorageDirectories()
        let title = proposedTitle.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !title.isEmpty else { return nil }

        var all = try loadAllStrict()
        guard let index = all.firstIndex(where: { $0.id == id }) else { return nil }
        let existing = all[index]
        let updated = FreestyleRecording(
            id: existing.id,
            title: title,
            createdAt: existing.createdAt,
            key: existing.key,
            layoutRawValue: existing.layoutRawValue,
            audioFileName: existing.audioFileName,
            notes: existing.notes,
            duration: existing.duration,
            source: existing.source,
            arrangement: existing.arrangement
        )
        all[index] = updated
        try writeIndex(all.sorted { $0.createdAt > $1.createdAt })
        return updated
    }

    @discardableResult
    func removeAudio(id: UUID) throws -> FreestyleRecording? {
        try ensureStorageDirectories()
        var all = try loadAllStrict()
        guard let index = all.firstIndex(where: { $0.id == id }) else { return nil }

        let existing = all[index]
        guard !existing.notes.isEmpty else {
            throw FreestyleRecordingStoreError.cannotRemoveAudioWithoutNotes
        }

        let updated = FreestyleRecording(
            id: existing.id,
            title: existing.title,
            createdAt: existing.createdAt,
            key: existing.key,
            layoutRawValue: existing.layoutRawValue,
            audioFileName: nil,
            notes: existing.notes,
            duration: existing.duration,
            source: existing.source,
            arrangement: existing.arrangement
        )
        all[index] = updated
        try writeIndex(all, removingAudioFrom: existing)
        return updated
    }

    func savePendingTake(_ take: RecoverableSongTake) throws {
        try fileManager.createDirectory(at: pendingTakesDirectory, withIntermediateDirectories: true)
        try encoder.encode(take).write(to: pendingTakeURL(id: take.id), options: .atomic)
    }

    func removePendingTake(id: UUID) throws {
        try removeIfPresent(pendingTakeURL(id: id))
    }

    func loadPendingTakes() -> [RecoverableSongTake] {
        let savedIDs = (try? loadAllStrict()).map { Set($0.map(\.id)) } ?? []
        let files = (try? fileManager.contentsOfDirectory(at: pendingTakesDirectory, includingPropertiesForKeys: nil)) ?? []
        return files.compactMap { url in
            guard let data = try? Data(contentsOf: url),
                  let take = try? decoder.decode(RecoverableSongTake.self, from: data),
                  take.audioFileName == "\(take.id.uuidString).m4a" else { return nil }
            if savedIDs.contains(take.id) {
                try? removeIfPresent(url)
                return nil
            }
            let audioURL = audioURL(forFileName: take.audioFileName)
            guard fileManager.fileExists(atPath: audioURL.path) || !take.capturedNotes.isEmpty else { return nil }
            return take
        }.sorted { $0.createdAt < $1.createdAt }
    }

    func discardPendingTake(_ take: RecoverableSongTake) throws {
        try removeIfPresent(audioURL(forFileName: take.audioFileName))
        try removePendingTake(id: take.id)
    }

    func audioURL(for recording: FreestyleRecording) -> URL? {
        guard let audioFileName = recording.audioFileName, !audioFileName.isEmpty else { return nil }
        return audioDirectoryURL.appendingPathComponent(audioFileName)
    }

    func audioURL(forFileName fileName: String) -> URL {
        audioDirectoryURL.appendingPathComponent(fileName)
    }

    private var documentsDirectoryURL: URL {
        if let documentsDirectoryOverride {
            return documentsDirectoryOverride
        }
        return fileManager.urls(for: .documentDirectory, in: .userDomainMask)[0]
    }

    private var indexURL: URL {
        documentsDirectoryURL.appendingPathComponent("freestyle_recordings_index.json")
    }

    private var audioDirectoryURL: URL {
        documentsDirectoryURL.appendingPathComponent("FreestyleAudio", isDirectory: true)
    }

    private var pendingTakesDirectory: URL {
        documentsDirectoryURL.appendingPathComponent("PendingTakes", isDirectory: true)
    }

    private func pendingTakeURL(id: UUID) -> URL {
        pendingTakesDirectory.appendingPathComponent(id.uuidString).appendingPathExtension("json")
    }

    private var pendingRemovalsDirectory: URL {
        documentsDirectoryURL.appendingPathComponent("PendingAudioRemovals", isDirectory: true)
    }

    private func writeIndex(_ recordings: [FreestyleRecording], removingAudioFrom recording: FreestyleRecording) throws {
        guard let fileName = recording.audioFileName, !fileName.isEmpty,
              !recordings.contains(where: { $0.audioFileName == fileName }) else {
            try writeIndex(recordings)
            return
        }

        // The marker survives a crash between committing the index and deleting the audio.
        try fileManager.createDirectory(at: pendingRemovalsDirectory, withIntermediateDirectories: true)
        let marker = pendingRemovalsDirectory.appendingPathComponent(recording.id.uuidString)
        try encoder.encode(fileName).write(to: marker, options: .atomic)
        do {
            try writeIndex(recordings)
        } catch {
            try? removeIfPresent(marker)
            throw error
        }
        do {
            try finishAudioRemoval(fileName: fileName, marker: marker)
        } catch {
            throw FreestyleRecordingStoreError.audioRemovalPending
        }
    }

    private func retryAudioRemovals(referencedBy recordings: [FreestyleRecording]) {
        guard let markers = try? fileManager.contentsOfDirectory(at: pendingRemovalsDirectory, includingPropertiesForKeys: nil) else { return }
        let referencedFiles = Set(recordings.compactMap(\.audioFileName))
        for marker in markers {
            guard let data = try? Data(contentsOf: marker),
                  let fileName = try? decoder.decode(String.self, from: data) else { continue }
            if referencedFiles.contains(fileName) {
                // The index still points to the file, so the deletion never committed.
                try? removeIfPresent(marker)
            } else {
                try? finishAudioRemoval(fileName: fileName, marker: marker)
            }
        }
    }

    private func finishAudioRemoval(fileName: String, marker: URL) throws {
        guard !fileName.isEmpty, fileName != ".", fileName != "..",
              fileName == (fileName as NSString).lastPathComponent else {
            throw FreestyleRecordingStoreError.audioRemovalPending
        }
        try removeIfPresent(audioURL(forFileName: fileName))
        try removeIfPresent(marker)
    }

    private func removeIfPresent(_ url: URL) throws {
        do {
            try fileManager.removeItem(at: url)
        } catch let error as CocoaError where error.code == .fileNoSuchFile {
            return
        }
    }

    private func ensureStorageDirectories() throws {
        var isDirectory: ObjCBool = false
        if fileManager.fileExists(atPath: audioDirectoryURL.path, isDirectory: &isDirectory) {
            guard isDirectory.boolValue else {
                throw FreestyleRecordingStoreError.unableToCreateStorage
            }
            return
        }
        try fileManager.createDirectory(at: audioDirectoryURL, withIntermediateDirectories: true)
    }

    private func writeIndex(_ recordings: [FreestyleRecording]) throws {
        let data = try encoder.encode(recordings)
        try data.write(to: indexURL, options: .atomic)
        Self.sharedCaches[indexURL.standardizedFileURL] = recordings
    }
}
