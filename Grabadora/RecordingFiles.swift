import Foundation

struct TimedText: Codable, Identifiable, Sendable {
    let id: UUID
    let seconds: TimeInterval
    let text: String
}

/// El MP4 y sus archivos auxiliares se enlazan por el nombre base del video.
struct RecordingFiles: Identifiable, Sendable {
    enum TextTrack: String, CaseIterable, Sendable {
        case notes, transcript

        var title: String { self == .notes ? "Notas" : "Transcripción" }
        var emptyMessage: String {
            self == .notes ? "Esta grabación no tiene notas." : "Esta grabación no tiene transcripción."
        }
    }

    private struct MeetingMetadata: Codable {
        var title: String?
    }

    let video: URL
    private let customTitle: String?

    init(video: URL, customTitle: String? = nil) {
        self.video = video
        self.customTitle = customTitle
    }

    var id: URL { video }
    var title: String { customTitle ?? defaultTitle }

    var defaultTitle: String {
        let stem = video.deletingPathExtension().lastPathComponent
        let prefix = "Grabación "
        if stem.hasPrefix(prefix),
           let match = stem.dropFirst(prefix.count).wholeMatch(
               of: #/([0-9]{4})-([0-9]{2})-([0-9]{2}) ([0-9]{2})-([0-9]{2})-[0-9]{2}-([0-9A-Fa-f]{8})/#
           ) {
            let (_, year, month, day, hour, minute, code) = match.output
            return "\(day)-\(month)-\(year.suffix(2)) \(hour):\(minute) · \(code)"
        }
        if let match = stem.wholeMatch(of: #/([0-9]{2}-[0-9]{2}-[0-9]{2} [0-9]{2})-([0-9]{2})-([0-9A-Fa-f]{8})/#) {
            let (_, dateAndHour, minute, code) = match.output
            return "\(dateAndHour):\(minute) · \(code)"
        }
        return stem
    }

    static func filename(for date: Date, id: UUID) -> String {
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "en_US_POSIX")
        formatter.dateFormat = "dd-MM-yy HH-mm"
        return "\(formatter.string(from: date))-\(id.uuidString.prefix(8)).mp4"
    }

    func saveTitle(_ title: String) throws -> RecordingFiles {
        guard FileManager.default.fileExists(atPath: video.path) else {
            throw CocoaError(.fileNoSuchFile)
        }
        let override = title == defaultTitle ? nil : title
        let metadata = MeetingMetadata(title: override)
        try JSONEncoder().encode(metadata).write(to: Self.metadataURL(for: video), options: .atomic)
        return RecordingFiles(video: video, customTitle: override)
    }

    func read(_ track: TextTrack) throws -> [TimedText] {
        let data: Data
        do {
            data = try Data(contentsOf: textURL(for: track))
        } catch let error as CocoaError where error.code == .fileReadNoSuchFile {
            return []
        }
        return try JSONDecoder().decode([TimedText].self, from: data)
    }

    func write(_ entries: [TimedText], to track: TextTrack) throws {
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
        try encoder.encode(entries).write(to: textURL(for: track), options: .atomic)
    }

    private func textURL(for track: TextTrack) -> URL {
        video.deletingPathExtension().appendingPathExtension("\(track.rawValue).json")
    }

    private static func metadataURL(for video: URL) -> URL {
        video.deletingPathExtension().appendingPathExtension("meeting.json")
    }

    static func list(in folder: URL, excluding activeFile: URL?) throws -> [RecordingFiles] {
        let keys: Set<URLResourceKey> = [.isRegularFileKey, .creationDateKey]
        let files: [URL]
        do {
            files = try FileManager.default.contentsOfDirectory(at: folder, includingPropertiesForKeys: Array(keys),
                                                               options: [.skipsHiddenFiles])
        } catch let error as CocoaError where error.code == .fileReadNoSuchFile {
            return []
        }
        let activePath = activeFile?.resolvingSymlinksInPath().path
        return try files.compactMap { file -> (files: RecordingFiles, date: Date)? in
            guard file.pathExtension.caseInsensitiveCompare("mp4") == .orderedSame,
                  file.resolvingSymlinksInPath().path != activePath else { return nil }
            let values = try file.resourceValues(forKeys: keys)
            guard values.isRegularFile == true else { return nil }
            let metadata = try? JSONDecoder().decode(MeetingMetadata.self, from: Data(contentsOf: metadataURL(for: file)))
            let recording = RecordingFiles(video: file, customTitle: metadata?.title)
            return (recording, values.creationDate ?? .distantPast)
        }
        .sorted { left, right in
            left.date == right.date
                ? left.files.video.lastPathComponent > right.files.video.lastPathComponent
                : left.date > right.date
        }
        .map(\.files)
    }
}

func recordingTimestamp(_ seconds: TimeInterval) -> String {
    guard seconds.isFinite, seconds >= 0, seconds < Double(Int.max) else { return "—" }
    let wholeSeconds = Int(seconds)
    let minutes = wholeSeconds / 60 % 60
    let remainder = wholeSeconds % 60
    if wholeSeconds >= 3600 {
        return String(format: "%lld:%02lld:%02lld", wholeSeconds / 3600, minutes, remainder)
    }
    return String(format: "%02lld:%02lld", minutes, remainder)
}
