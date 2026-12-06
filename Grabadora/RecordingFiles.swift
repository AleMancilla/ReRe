import Foundation

struct TimedText: Codable, Identifiable, Sendable {
    let id: UUID
    let seconds: TimeInterval
    let text: String
}

struct RecordingFiles: Identifiable, Sendable {
    enum TextTrack: String, CaseIterable, Sendable {
        case notes, transcript

        var title: String { self == .notes ? "Notas" : "Transcripción" }
        var emptyMessage: String {
            self == .notes ? "Esta grabación no tiene notas." : "Esta grabación no tiene transcripción."
        }
    }

    let video: URL
    var id: URL { video }
    var title: String { video.deletingPathExtension().lastPathComponent }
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
            return (RecordingFiles(video: file), values.creationDate ?? .distantPast)
        }
        .sorted { left, right in
            left.date == right.date ? left.files.title > right.files.title : left.date > right.date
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
