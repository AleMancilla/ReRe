import Foundation

struct RecordingNote: Codable, Identifiable {
    let id: UUID
    let seconds: TimeInterval
    let text: String
}

struct RecordingFiles: Identifiable {
    let video: URL
    var id: URL { video }
    var title: String { video.deletingPathExtension().lastPathComponent }
    var notesURL: URL { video.deletingPathExtension().appendingPathExtension("notes.json") }

    func readNotes() throws -> [RecordingNote] {
        let data: Data
        do {
            data = try Data(contentsOf: notesURL)
        } catch let error as CocoaError where error.code == .fileReadNoSuchFile {
            // Older recordings and recordings without notes have no companion file.
            return []
        }
        return try JSONDecoder().decode([RecordingNote].self, from: data)
    }

    func writeNotes(_ notes: [RecordingNote]) throws {
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
        try encoder.encode(notes).write(to: notesURL, options: .atomic)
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
