import Foundation

nonisolated enum SongLinkProvider: String, Codable, Equatable {
    case spotify
    case youtube
    case appleMusic
    case directAudio
    case web

    var displayName: String {
        switch self {
        case .spotify: return "Spotify"
        case .youtube: return "YouTube"
        case .appleMusic: return "Apple Music"
        case .directAudio: return "audio"
        case .web: return "web"
        }
    }
}

nonisolated struct SongLinkDescriptor: Equatable {
    let url: URL
    let provider: SongLinkProvider

    static func parse(_ text: String) throws -> SongLinkDescriptor {
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard let url = URL(string: trimmed),
              let scheme = url.scheme?.lowercased(),
              let host = url.host?.lowercased(),
              !host.isEmpty else {
            throw SongLinkImportError.invalidLink
        }

        guard scheme == "https" else {
            if scheme == "http" {
                throw SongLinkImportError.httpsRequired
            }
            throw SongLinkImportError.invalidLink
        }

        let provider: SongLinkProvider
        if host == "open.spotify.com" || host == "spotify.link" || host.hasSuffix(".spotify.com") {
            provider = .spotify
        } else if host == "youtu.be" || host == "youtube.com" || host.hasSuffix(".youtube.com") {
            provider = .youtube
        } else if host == "music.apple.com" || host.hasSuffix(".music.apple.com") {
            provider = .appleMusic
        } else if Self.audioExtensions.contains(url.pathExtension.lowercased()) {
            guard !isPrivateOrLocalHost(host) else {
                throw SongLinkImportError.invalidLink
            }
            provider = .directAudio
        } else {
            provider = .web
        }

        return SongLinkDescriptor(url: url, provider: provider)
    }

    private static let audioExtensions: Set<String> = [
        "aac", "aif", "aiff", "caf", "flac", "m4a", "mp3", "wav"
    ]

    private static func isPrivateOrLocalHost(_ host: String) -> Bool {
        let cleanHost = host.trimmingCharacters(in: CharacterSet(charactersIn: "[]"))
        if cleanHost == "localhost"
            || cleanHost.hasSuffix(".local")
            || cleanHost == "::1"
            || cleanHost == "::" {
            return true
        }
        let octets = cleanHost.split(separator: ".").compactMap { Int($0) }
        guard octets.count == 4, octets.allSatisfy({ (0...255).contains($0) }) else {
            return false
        }
        switch (octets[0], octets[1]) {
        case (10, _), (127, _), (0, _):
            return true
        case (169, 254):
            return true
        case (172, 16...31):
            return true
        case (192, 168):
            return true
        default:
            return false
        }
    }
}

nonisolated struct LinkedSongTranscription {
    let title: String
    let bpm: Int
    let key: String
    let notes: [HarmonicaNoteEvent]
    let arrangement: HarmonicaArrangementSummary
}

nonisolated enum SongLinkImportResult {
    case downloadedAudio(URL, suggestedTitle: String?)
    case transcription(LinkedSongTranscription)
}

nonisolated enum SongLinkImportError: LocalizedError, Equatable {
    case invalidLink
    case httpsRequired
    case unsupportedWebLink
    case licensedServiceRequired(SongLinkProvider)
    case downloadFailed
    case fileTooLarge
    case unsupportedContentType
    case serviceError(String)
    case invalidServiceResponse
    case noPlayableNotes

    var errorDescription: String? {
        switch self {
        case .invalidLink:
            return "Paste a complete https song link."
        case .httpsRequired:
            return "Use an https link so the song download is encrypted."
        case .unsupportedWebLink:
            return "That page does not expose an audio file. Use a direct audio-file link or import the file from Files."
        case .licensedServiceRequired(let provider):
            return "The app recognized this as a \(provider.displayName) link, but \(provider.displayName) does not permit the app to extract its audio. Configure a licensed transcription service or import an audio file you can use."
        case .downloadFailed:
            return "The linked audio file could not be downloaded."
        case .fileTooLarge:
            return "The linked audio file is larger than the 200 MB import limit."
        case .unsupportedContentType:
            return "That link returned a web page instead of a direct audio file."
        case .serviceError(let message):
            return message
        case .invalidServiceResponse:
            return "The transcription service returned an invalid response."
        case .noPlayableNotes:
            return "The transcription did not contain notes playable on the selected harmonica."
        }
    }
}

/// Resolves direct audio links locally or delegates protected-service links to an optional,
/// licensed backend that returns note events rather than copyrighted source audio.
nonisolated struct SongLinkImportService {
    static let maxDownloadBytes: Int64 = 200 * 1_024 * 1_024

    private let session: URLSession
    private let transcriptionEndpoint: URL?

    init(
        session: URLSession = .shared,
        transcriptionEndpoint: URL? = SongLinkImportService.configuredEndpoint
    ) {
        self.session = session
        self.transcriptionEndpoint = transcriptionEndpoint
    }

    func resolve(
        _ descriptor: SongLinkDescriptor,
        layout: HarmonicaLayout,
        key: String
    ) async throws -> SongLinkImportResult {
        if descriptor.provider == .directAudio {
            let downloaded = try await downloadAudio(from: descriptor.url)
            return .downloadedAudio(downloaded.url, suggestedTitle: downloaded.suggestedTitle)
        }

        guard descriptor.provider != .web else {
            throw SongLinkImportError.unsupportedWebLink
        }
        guard let transcriptionEndpoint else {
            throw SongLinkImportError.licensedServiceRequired(descriptor.provider)
        }

        var request = URLRequest(url: transcriptionEndpoint)
        request.httpMethod = "POST"
        request.timeoutInterval = 30
        request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        if let token = Self.configuredAPIToken {
            request.setValue("Bearer \(token)", forHTTPHeaderField: "Authorization")
        }
        request.httpBody = try JSONEncoder().encode(
            TranscriptionRequest(
                sourceURL: descriptor.url,
                provider: descriptor.provider,
                harmonicaKey: key,
                layout: layout.rawValue
            )
        )

        let (data, response) = try await session.data(for: request)
        guard let httpResponse = response as? HTTPURLResponse else {
            throw SongLinkImportError.invalidServiceResponse
        }
        guard (200..<300).contains(httpResponse.statusCode) else {
            if let errorPayload = try? JSONDecoder().decode(TranscriptionErrorResponse.self, from: data),
               !errorPayload.error.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                throw SongLinkImportError.serviceError(errorPayload.error)
            }
            throw SongLinkImportError.invalidServiceResponse
        }
        guard let payload = try? JSONDecoder().decode(TranscriptionResponse.self, from: data) else {
            throw SongLinkImportError.invalidServiceResponse
        }

        let arrangement = Self.arrange(events: payload.notes, layout: layout)
        let notes = arrangement.notes
        guard !notes.isEmpty else { throw SongLinkImportError.noPlayableNotes }
        return .transcription(
            LinkedSongTranscription(
                title: payload.title.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
                    ? "Linked Song"
                    : payload.title,
                bpm: min(300, max(30, payload.bpm ?? 90)),
                key: key,
                notes: notes,
                arrangement: arrangement.summary
            )
        )
    }

    static func playableEvents(
        from events: [HarmonicaNoteEvent],
        layout: HarmonicaLayout
    ) -> [HarmonicaNoteEvent] {
        arrange(events: events, layout: layout).notes
    }

    /// Legacy events are sequential. Timed responses may contain simultaneous notes;
    /// sourceNotes carries a chord group without requiring a new provider contract.
    static func arrange(events: [HarmonicaNoteEvent], layout: HarmonicaLayout) -> HarmonicaArrangement {
        struct TimedPitch {
            let start: Double
            let end: Double
            let frequencies: [Double]
        }
        let boundaryEpsilon = 1e-5
        var cursor = 0.0
        var timed: [TimedPitch] = []
        for event in events {
            guard event.duration.isFinite, event.duration > 0 else { continue }
            let start = event.startTime ?? cursor
            guard start.isFinite, start >= 0 else { continue }
            let end = start + event.duration
            guard end.isFinite else { continue }
            cursor = max(cursor, end)
            let source = event.sourceNotes?.isEmpty == false ? event.sourceNotes! : [event.note]
            let frequencies = source.compactMap { NoteMapper.frequency(for: $0) }
            timed.append(TimedPitch(start: start, end: end, frequencies: frequencies))
        }
        // Sweep time boundaries to retain overlaps and gaps in O(n log n), not O(n²).
        struct Boundary {
            let time: Double
            let index: Int
            let starts: Bool
        }
        let boundaries = timed.enumerated().flatMap { index, item in
            [Boundary(time: item.start, index: index, starts: true), Boundary(time: item.end, index: index, starts: false)]
        }.sorted { $0.time < $1.time }
        var active: Set<Int> = []
        var observations: [PitchObservation] = []
        var time = 0.0
        var index = 0
        while index < boundaries.count {
            let nextTime = boundaries[index].time
            if nextTime - time > boundaryEpsilon {
                observations.append(PitchObservation(
                    frequencies: active.sorted().flatMap { timed[$0].frequencies },
                    duration: nextTime - time,
                    startsNewNote: active.contains { abs(timed[$0].start - time) <= boundaryEpsilon }
                ))
            }
            while index < boundaries.count, boundaries[index].time - nextTime <= boundaryEpsilon {
                let boundary = boundaries[index]
                if boundary.starts { active.insert(boundary.index) } else { active.remove(boundary.index) }
                index += 1
            }
            time = nextTime
        }
        return HarmonicaArrangement.make(from: observations, layout: layout, minimumRunDuration: 0)
    }

    @concurrent
    private func downloadAudio(from url: URL) async throws -> (url: URL, suggestedTitle: String?) {
        var request = URLRequest(url: url)
        request.timeoutInterval = 60
        let limit = AudioDownloadLimit(maxBytes: Self.maxDownloadBytes)

        let temporaryURL: URL
        let response: URLResponse
        do {
            (temporaryURL, response) = try await session.download(for: request, delegate: limit)
        } catch {
            if limit.wasExceeded { throw SongLinkImportError.fileTooLarge }
            try Task.checkCancellation()
            if (error as? URLError)?.code == .cancelled { throw CancellationError() }
            throw SongLinkImportError.downloadFailed
        }
        defer { try? FileManager.default.removeItem(at: temporaryURL) }
        try Task.checkCancellation()

        guard let httpResponse = response as? HTTPURLResponse,
              (200..<300).contains(httpResponse.statusCode) else {
            throw SongLinkImportError.downloadFailed
        }
        if let mimeType = httpResponse.mimeType?.lowercased(),
           mimeType == "text/html" || mimeType == "application/xhtml+xml" {
            throw SongLinkImportError.unsupportedContentType
        }
        guard let fileSize = try? temporaryURL.resourceValues(forKeys: [.fileSizeKey]).fileSize else {
            throw SongLinkImportError.downloadFailed
        }
        guard !limit.wasExceeded, httpResponse.expectedContentLength <= Self.maxDownloadBytes,
              Int64(fileSize) <= Self.maxDownloadBytes else {
            throw SongLinkImportError.fileTooLarge
        }

        let namedURL = FileManager.default.temporaryDirectory
            .appendingPathComponent("linked-song-\(UUID().uuidString).\(url.pathExtension.lowercased())")
        do {
            try FileManager.default.moveItem(at: temporaryURL, to: namedURL)
        } catch {
            throw SongLinkImportError.downloadFailed
        }
        let rawName = url.deletingPathExtension().lastPathComponent
        let title = (rawName.removingPercentEncoding ?? rawName).trimmingCharacters(in: .whitespacesAndNewlines)
        return (namedURL, title.isEmpty || title == "/" ? nil : title)
    }

    private static var configuredEndpoint: URL? {
        guard let value = Bundle.main.object(
            forInfoDictionaryKey: "HarmonicaTranscriptionAPIURL"
        ) as? String else { return nil }
        return URL(string: value)
    }

    private static var configuredAPIToken: String? {
        guard let value = Bundle.main.object(
            forInfoDictionaryKey: "HarmonicaTranscriptionAPIToken"
        ) as? String,
              !value.isEmpty else { return nil }
        return value
    }
}

// URLSession writes the response to disk and reports progress on its delegate queue.
nonisolated private final class AudioDownloadLimit: NSObject, URLSessionDownloadDelegate, @unchecked Sendable {
    private let maxBytes: Int64
    private let lock = NSLock()
    private var exceeded = false

    init(maxBytes: Int64) {
        self.maxBytes = maxBytes
    }

    var wasExceeded: Bool {
        lock.withLock { exceeded }
    }

    func urlSession(
        _ session: URLSession,
        downloadTask: URLSessionDownloadTask,
        didWriteData bytesWritten: Int64,
        totalBytesWritten: Int64,
        totalBytesExpectedToWrite: Int64
    ) {
        guard totalBytesWritten > maxBytes || totalBytesExpectedToWrite > maxBytes else { return }
        lock.withLock { exceeded = true }
        downloadTask.cancel()
    }

    func urlSession(_ session: URLSession, downloadTask: URLSessionDownloadTask, didFinishDownloadingTo location: URL) {}
}

nonisolated private struct TranscriptionRequest: Encodable {
    let sourceURL: URL
    let provider: SongLinkProvider
    let harmonicaKey: String
    let layout: String
}

nonisolated private struct TranscriptionResponse: Decodable {
    let title: String
    let bpm: Int?
    let notes: [HarmonicaNoteEvent]
}

nonisolated private struct TranscriptionErrorResponse: Decodable {
    let error: String
}
