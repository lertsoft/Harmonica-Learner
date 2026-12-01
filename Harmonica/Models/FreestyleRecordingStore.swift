import Foundation

enum FreestyleRecordingStoreError: LocalizedError {
    case unableToCreateStorage
    case unreadableIndex(Error)
    case invalidImportDestination
    case cannotRemoveAudioWithoutNotes
    case audioRemovalPending

    var errorDescription: String? {
        switch self {
        case .unableToCreateStorage:
            return "Unable to create local freestyle recording storage."
        case .unreadableIndex:
            return "Unable to read your saved practice library without risking existing songs."
        case .invalidImportDestination:
            return "A unique destination for the imported audio could not be created."
        case .cannotRemoveAudioWithoutNotes:
            return "Audio-only recordings have no captured notes. Delete the recording instead."
        case .audioRemovalPending:
            return "The library was updated. Harmonica will retry deleting the audio file automatically."
        }
    }
}

final class FreestyleRecordingStore {
    private struct LibraryIndex: Codable {
        let recordings: [FreestyleRecording]
        let successfulImports: Int
    }

    private struct PendingAudioRemoval: Codable {
        let fileName: String
        let requiredCommittedRecordingID: UUID?
    }

    static let shared = FreestyleRecordingStore()
    private static var sharedCaches: [URL: LibraryIndex] = [:]
    private static var activeImportMarkers: Set<URL> = []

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
        try loadIndex().recordings
    }

    func successfulImportCount() throws -> Int {
        try loadIndex().successfulImports
    }

    private func loadIndex() throws -> LibraryIndex {
        try ensureStorageDirectories()
        let cacheKey = indexURL.standardizedFileURL
        if let cached = Self.sharedCaches[cacheKey] {
            return cached
        }
        guard fileManager.fileExists(atPath: indexURL.path) else {
            let index = LibraryIndex(recordings: [], successfulImports: 0)
            Self.sharedCaches[cacheKey] = index
            return index
        }
        do {
            let data = try Data(contentsOf: indexURL)
            let decoded: LibraryIndex
            if let legacy = try? decoder.decode([FreestyleRecording].self, from: data) {
                decoded = LibraryIndex(
                    recordings: legacy,
                    successfulImports: legacy.filter { $0.source.countsTowardImportAllowance }.count
                )
            } else {
                decoded = try decoder.decode(LibraryIndex.self, from: data)
            }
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
            retryImportedAudioCleanup(referencedBy: decoded)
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

    @discardableResult
    func save(
        _ recording: FreestyleRecording,
        importCountFloor: Int = 0,
        discardingAudioFrom take: RecoverableSongTake? = nil
    ) throws -> Int {
        let index = try loadIndex()
        var all = index.recordings.filter { $0.id != recording.id }
        let isNewImport = all.count == index.recordings.count && recording.source.countsTowardImportAllowance
        let previousCount = max(index.successfulImports, importCountFloor)
        let successfulImports = isNewImport && previousCount < Int.max ? previousCount + 1 : previousCount
        all.append(recording)
        let sorted = all.sorted { $0.createdAt > $1.createdAt }
        if let take {
            do {
                try writeIndex(
                    sorted,
                    removingAudioFile: take.audioFileName,
                    id: take.id,
                    successfulImports: successfulImports,
                    requiresCommittedRecordingID: recording.id
                )
            } catch FreestyleRecordingStoreError.audioRemovalPending {
                // The recording committed. The existing cleanup journal will retry the unlink.
            }
        } else {
            try writeIndex(sorted, successfulImports: successfulImports)
        }
        try? removePendingTake(id: recording.id)
        return successfulImports
    }

    func delete(id: UUID) throws {
        try ensureStorageDirectories()
        var all = try loadAllStrict()
        guard let index = all.firstIndex(where: { $0.id == id }) else { return }
        // A leftover recovery manifest must not offer this item again after its row is gone.
        try removePendingTake(id: id)
        let recording = all.remove(at: index)
        try writeIndex(all, removingAudioFile: recording.audioFileName, id: recording.id)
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
        try writeIndex(
            all,
            removingAudioFile: existing.audioFileName,
            id: existing.id,
            requiresCommittedRecordingID: existing.id
        )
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
        guard let saved = try? loadAllStrict() else { return [] }
        let savedIDs = Set(saved.map(\.id))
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
        let saved = try loadAllStrict()
        if !saved.contains(where: { $0.audioFileName == take.audioFileName }) {
            try removeIfPresent(audioURL(forFileName: take.audioFileName))
        }
        try removePendingTake(id: take.id)
    }

    // Mark the destination before a worker can put bytes there. The marker
    // remains until either the index owns the file or the file has been removed.
    func prepareImportedAudio(id: UUID, fileExtension: String) throws -> URL {
        try ensureStorageDirectories()
        guard !fileExtension.isEmpty, !fileExtension.contains("/"), !fileExtension.contains(".") else {
            throw FreestyleRecordingStoreError.invalidImportDestination
        }
        let fileName = "\(id.uuidString).\(fileExtension)"
        let marker = importMarker(for: fileName)
        let destination = audioURL(forFileName: fileName)
        guard !fileManager.fileExists(atPath: marker.path),
              !fileManager.fileExists(atPath: destination.path) else {
            throw FreestyleRecordingStoreError.invalidImportDestination
        }
        try fileManager.createDirectory(at: pendingImportsDirectory, withIntermediateDirectories: true)
        try Data().write(to: marker, options: .atomic)
        Self.activeImportMarkers.insert(marker)
        return destination
    }

    func finishImportedAudio(at url: URL) {
        let marker = importMarker(for: url.lastPathComponent)
        Self.activeImportMarkers.remove(marker)
        guard fileManager.fileExists(atPath: marker.path), let saved = try? loadAllStrict() else { return }
        reconcileImportedAudio(marker: marker, referencedFiles: Set(saved.compactMap(\.audioFileName)))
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

    private var pendingImportsDirectory: URL {
        documentsDirectoryURL.appendingPathComponent("PendingAudioImports", isDirectory: true)
    }

    private func importMarker(for fileName: String) -> URL {
        pendingImportsDirectory.appendingPathComponent(fileName).standardizedFileURL
    }

    private func retryImportedAudioCleanup(referencedBy recordings: [FreestyleRecording]) {
        guard let markers = try? fileManager.contentsOfDirectory(at: pendingImportsDirectory, includingPropertiesForKeys: nil) else { return }
        let referencedFiles = Set(recordings.compactMap(\.audioFileName))
        for marker in markers where !Self.activeImportMarkers.contains(marker.standardizedFileURL) {
            reconcileImportedAudio(marker: marker, referencedFiles: referencedFiles)
        }
    }

    private func reconcileImportedAudio(marker: URL, referencedFiles: Set<String>) {
        let fileName = marker.lastPathComponent
        guard UUID(uuidString: marker.deletingPathExtension().lastPathComponent) != nil else { return }
        if referencedFiles.contains(fileName) {
            try? removeIfPresent(marker)
        } else {
            try? finishAudioRemoval(fileName: fileName, marker: marker)
        }
    }

    private func writeIndex(
        _ recordings: [FreestyleRecording],
        removingAudioFile fileName: String?,
        id: UUID,
        successfulImports: Int? = nil,
        requiresCommittedRecordingID: UUID? = nil
    ) throws {
        guard let fileName, !fileName.isEmpty,
              !recordings.contains(where: { $0.audioFileName == fileName }) else {
            try writeIndex(recordings, successfulImports: successfulImports)
            return
        }

        // The marker survives a crash between committing the index and deleting the audio.
        try fileManager.createDirectory(at: pendingRemovalsDirectory, withIntermediateDirectories: true)
        let marker = pendingRemovalsDirectory.appendingPathComponent(id.uuidString)
        let removal = PendingAudioRemoval(
            fileName: fileName,
            requiredCommittedRecordingID: requiresCommittedRecordingID
        )
        try encoder.encode(removal).write(to: marker, options: .atomic)
        do {
            try writeIndex(recordings, successfulImports: successfulImports)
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
        let committedIDs = Set(recordings.map(\.id))
        for marker in markers {
            guard let data = try? Data(contentsOf: marker) else { continue }
            let removal: PendingAudioRemoval
            if let decoded = try? decoder.decode(PendingAudioRemoval.self, from: data) {
                removal = decoded
            } else if let legacyFileName = try? decoder.decode(String.self, from: data) {
                removal = PendingAudioRemoval(fileName: legacyFileName, requiredCommittedRecordingID: nil)
            } else {
                continue
            }

            if referencedFiles.contains(removal.fileName) {
                // The index still points to the file, so the deletion never committed.
                try? removeIfPresent(marker)
            } else if let requiredID = removal.requiredCommittedRecordingID, !committedIDs.contains(requiredID) {
                // The notes-only row never committed, so preserve the pending audio file.
                try? removeIfPresent(marker)
            } else {
                try? finishAudioRemoval(fileName: removal.fileName, marker: marker)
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

    private func writeIndex(_ recordings: [FreestyleRecording], successfulImports: Int? = nil) throws {
        let count = try successfulImports ?? loadIndex().successfulImports
        let index = LibraryIndex(recordings: recordings, successfulImports: count)
        let data = try encoder.encode(index)
        try data.write(to: indexURL, options: .atomic)
        Self.sharedCaches[indexURL.standardizedFileURL] = index
    }
}
