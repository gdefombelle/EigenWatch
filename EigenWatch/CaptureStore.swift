import AVFoundation
import Foundation

struct Capture: Codable, Identifiable {
    struct Segment: Codable {
        let index: Int
        let duration: TimeInterval
    }

    struct Marker: Codable, Identifiable {
        let id: UUID
        let date: Date
        let offset: TimeInterval
    }

    struct Location: Codable {
        let latitude: Double
        let longitude: Double
        let horizontalAccuracy: Double
    }

    struct Result: Codable {
        let title: String?
        let status: ProcessingStatus
        let projectName: String?
        let threadName: String?

        enum ProcessingStatus: String, Codable {
            case processing, ready, failed
        }
    }

    let id: UUID
    let date: Date
    var segments: [Segment] = []
    var markers: [Marker] = []
    var location: Location?
    var accountID: String?
    var endedAt: Date?
    var result: Result?
    var legacyFilename: String?

    var duration: TimeInterval { segments.reduce(0) { $0 + $1.duration } }
}

struct CaptureStore {
    static let quota = 128_000_000
    private static let freeSpaceReserve = 64_000_000
    private static let segmentReserve = 1_000_000

    enum StorageError: Error { case limitReached }
    let directory: URL
    private let files = FileManager.default

    init(directory: URL = URL.applicationSupportDirectory.appending(path: "EigenWatch")) {
        self.directory = directory
    }

    func save(_ capture: Capture) throws {
        let folder = folder(for: capture)
        try files.createDirectory(at: folder, withIntermediateDirectories: true)
        try JSONEncoder().encode(capture).write(to: folder.appending(path: "capture.json"), options: .atomic)
    }

    func audioURL(for capture: Capture, index: Int) -> URL {
        if let legacy = capture.legacyFilename { return directory.appending(path: legacy) }
        return folder(for: capture).appending(path: "\(index).m4a")
    }

    func usage() throws -> Int {
        var enumerationError: (any Error)?
        guard let entries = files.enumerator(at: directory, includingPropertiesForKeys: [.fileSizeKey, .isRegularFileKey],
                                             errorHandler: { _, error in
                                                 enumerationError = error
                                                 return false
                                             }) else { throw CocoaError(.fileReadUnknown) }
        var bytes = 0
        for case let url as URL in entries {
            let properties = try url.resourceValues(forKeys: [.fileSizeKey, .isRegularFileKey])
            if properties.isRegularFile == true { bytes += properties.fileSize ?? 0 }
        }
        if let enumerationError { throw enumerationError }
        return bytes
    }

    func requireCapacity() throws {
        let available = try directory.resourceValues(forKeys: [.volumeAvailableCapacityKey]).volumeAvailableCapacity
        guard try usage() <= Self.quota - Self.segmentReserve,
              available.map({ $0 >= Self.freeSpaceReserve + Self.segmentReserve }) ?? true else {
            throw StorageError.limitReached
        }
    }

    func remove(_ capture: Capture) throws {
        if let legacyFile = capture.legacyFilename {
            let audio = directory.appending(path: legacyFile)
            if files.fileExists(atPath: audio.path) { try files.removeItem(at: audio) }
        }
        try files.removeItem(at: folder(for: capture))
    }

    func duration(at url: URL) -> TimeInterval? {
        guard let audio = try? AVAudioFile(forReading: url), audio.length > 0 else { return nil }
        return Double(audio.length) / audio.processingFormat.sampleRate
    }

    func load() throws -> [Capture] {
        try files.createDirectory(at: directory, withIntermediateDirectories: true)
        let entries = try files.contentsOfDirectory(at: directory, includingPropertiesForKeys: [.creationDateKey])
        var captures: [Capture] = []
        for url in entries {
            let metadata = url.appending(path: "capture.json")
            guard let id = UUID(uuidString: url.deletingPathExtension().lastPathComponent) else { continue }
            if url.pathExtension == "m4a" {
                guard !files.fileExists(atPath: folder(for: id).appending(path: "capture.json").path),
                      let duration = duration(at: url) else { continue }
                let date = (try? url.resourceValues(forKeys: [.creationDateKey]))?.creationDate ?? .distantPast
                var capture = Capture(id: id, date: date)
                capture.legacyFilename = url.lastPathComponent
                capture.segments = [.init(index: 0, duration: duration)]
                capture.endedAt = date.addingTimeInterval(duration)
                try save(capture)
                captures.append(capture)
                continue
            }

            guard files.fileExists(atPath: metadata.path) else { continue }
            var capture = try JSONDecoder().decode(Capture.self, from: Data(contentsOf: metadata))
            if capture.endedAt == nil {
                let recovered = try files.contentsOfDirectory(at: url, includingPropertiesForKeys: nil)
                    .filter { $0.pathExtension == "m4a" }
                    .compactMap { audio -> Capture.Segment? in
                        guard let index = Int(audio.deletingPathExtension().lastPathComponent),
                              let duration = duration(at: audio) else { return nil }
                        return .init(index: index, duration: duration)
                    }.sorted { $0.index < $1.index }
                capture.segments = recovered
                let finalizedDuration = capture.duration
                capture.markers.removeAll { $0.offset > finalizedDuration }
                try save(capture)
            }
            captures.append(capture)
        }
        // A legacy recording can be migrated while enumerating its directory.
        return Dictionary(captures.map { ($0.id, $0) }, uniquingKeysWith: { first, _ in first })
            .values.sorted { $0.date > $1.date }
    }

    private func folder(for capture: Capture) -> URL { folder(for: capture.id) }

    private func folder(for id: UUID) -> URL {
        directory.appending(path: id.uuidString, directoryHint: .isDirectory)
    }
}
