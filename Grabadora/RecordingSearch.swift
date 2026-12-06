import Foundation

enum RecordingSearchScope: String, CaseIterable, Sendable {
    case all = "Todo"
    case notes = "Notas"
    case transcript = "Transcripciones"
    case reports = "Informes"
}

struct RecordingSearchHit: Identifiable, Sendable {
    enum Destination: Hashable, Sendable {
        case text(RecordingFiles.TextTrack, entry: UUID)
        case report(ReportSelection, item: UUID)

        var label: String {
            switch self {
            case .text(.notes, _): "Nota"
            case .text(.transcript, _): "Transcripción"
            case .report(let selection, _): "Informe · \(selection.model.title) · \(selection.format.title)"
            }
        }
    }

    struct ID: Hashable {
        let video: URL
        let destination: Destination
    }

    struct Snippet: Sendable {
        let prefix: String
        let match: String
        let suffix: String
    }

    let files: RecordingFiles
    let destination: Destination
    let seconds: TimeInterval?
    let snippet: Snippet

    var id: ID { ID(video: files.video, destination: destination) }
}

struct RecordingSearch: Sendable {
    struct Result: Sendable {
        var hits: [RecordingSearchHit] = []
        var unreadableFiles = 0
    }

    let query: String
    let scope: RecordingSearchScope

    func run(in recordings: [RecordingFiles]) throws -> Result {
        let needle = normalized(query)
        guard !needle.isEmpty else { return Result() }
        var result = Result()

        for files in recordings {
            try Task.checkCancellation()
            if scope == .all || scope == .notes {
                do {
                    for note in try files.read(.notes) {
                        try Task.checkCancellation()
                        if let snippet = match(needle, in: note.text) {
                            result.hits.append(RecordingSearchHit(files: files, destination: .text(.notes, entry: note.id),
                                                                  seconds: validTime(note.seconds), snippet: snippet))
                        }
                    }
                } catch is CancellationError {
                    throw CancellationError()
                } catch {
                    result.unreadableFiles += 1
                }
            }
            if scope == .all || scope == .transcript {
                do {
                    let entries = try files.read(.transcript)
                    result.hits += try transcriptMatches(needle, entries: entries, files: files)
                } catch is CancellationError {
                    throw CancellationError()
                } catch {
                    result.unreadableFiles += 1
                }
            }
            if scope == .all || scope == .reports {
                for model in ReportModel.allCases {
                    for format in MeetingFormat.allCases {
                        try Task.checkCancellation()
                        let selection = ReportSelection(model: model, format: format)
                        do {
                            guard let report = try files.readReport(selection) else { continue }
                            result.hits += try reportMatches(needle, report: report, files: files)
                        } catch is CancellationError {
                            throw CancellationError()
                        } catch {
                            result.unreadableFiles += 1
                        }
                    }
                }
            }
        }
        return result
    }

    private func transcriptMatches(_ needle: String, entries: [TimedText], files: RecordingFiles) throws -> [RecordingSearchHit] {
        // Keep the start of each subtitle so a phrase can match across adjacent subtitles.
        var parts: [(entry: TimedText, text: String, start: Int)] = []
        var length = 0
        for entry in entries {
            try Task.checkCancellation()
            let text = normalized(entry.text)
            guard !text.isEmpty else { continue }
            parts.append((entry, text, length))
            length += text.utf16.count + 1
        }
        let text = parts.map(\.text).joined(separator: " ")
        let page = text as NSString
        var offset = 0
        var partIndex = 0
        var lastSource: UUID?
        var hits: [RecordingSearchHit] = []
        while offset < page.length {
            try Task.checkCancellation()
            let found = page.range(of: needle, options: Self.comparison,
                                   range: NSRange(location: offset, length: page.length - offset))
            guard found.location != NSNotFound, found.length > 0 else { break }
            offset = NSMaxRange(found)
            while partIndex + 1 < parts.count && parts[partIndex + 1].start <= found.location {
                partIndex += 1
            }
            let part = parts[partIndex]
            guard part.entry.id != lastSource else { continue }
            lastSource = part.entry.id
            let relative = found.location - part.start
            let localMatch = NSRange(location: relative, length: found.length)
            let snippet = NSMaxRange(localMatch) <= part.text.utf16.count
                ? makeSnippet(in: part.text, range: localMatch) : makeSnippet(in: text, range: found)
            hits.append(RecordingSearchHit(files: files, destination: .text(.transcript, entry: part.entry.id),
                                           seconds: validTime(part.entry.seconds), snippet: snippet))
        }
        return hits
    }

    private func reportMatches(_ needle: String, report: MeetingReport, files: RecordingFiles) throws -> [RecordingSearchHit] {
        var hits: [RecordingSearchHit] = []
        for section in report.sections {
            for item in section.items {
                try Task.checkCancellation()
                let destination = RecordingSearchHit.Destination.report(report.selection, item: item.id)
                let fields = [item.text, item.owner, item.deadline, section.title].compactMap { $0 }
                let time = item.evidence.lazy.compactMap { validTime($0.seconds) }.first
                if let snippet = fields.lazy.compactMap({ match(needle, in: $0) }).first {
                    hits.append(RecordingSearchHit(files: files, destination: destination, seconds: time, snippet: snippet))
                } else if let source = item.evidence.lazy.compactMap({ source in
                    match(needle, in: source.text).map { (source, $0) }
                }).first {
                    hits.append(RecordingSearchHit(files: files, destination: destination,
                                                   seconds: validTime(source.0.seconds) ?? time, snippet: source.1))
                }
            }
        }
        return hits
    }

    private static let comparison: String.CompareOptions = [.caseInsensitive, .diacriticInsensitive, .widthInsensitive]

    private func normalized(_ text: String) -> String {
        text.split(whereSeparator: \.isWhitespace).joined(separator: " ")
    }

    private func match(_ query: String, in input: String) -> RecordingSearchHit.Snippet? {
        let text = normalized(input)
        let found = (text as NSString).range(of: query, options: Self.comparison)
        guard found.location != NSNotFound else { return nil }
        return makeSnippet(in: text, range: found)
    }

    private func makeSnippet(in text: String, range: NSRange) -> RecordingSearchHit.Snippet {
        guard let match = Range(range, in: text) else {
            return RecordingSearchHit.Snippet(prefix: String(text.prefix(165)), match: "", suffix: "")
        }
        let start = text.index(match.lowerBound, offsetBy: -42, limitedBy: text.startIndex) ?? text.startIndex
        let end = text.index(match.upperBound, offsetBy: 88, limitedBy: text.endIndex) ?? text.endIndex
        return RecordingSearchHit.Snippet(
            prefix: (start == text.startIndex ? "" : "…") + text[start..<match.lowerBound],
            match: String(text[match]),
            suffix: text[match.upperBound..<end] + (end == text.endIndex ? "" : "…")
        )
    }

    private func validTime(_ seconds: TimeInterval) -> TimeInterval? {
        seconds.isFinite && seconds >= 0 ? seconds : nil
    }
}
