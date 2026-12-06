import AVFoundation
import NaturalLanguage
import Speech
import SwiftUI

enum TranscriptLanguage: String, CaseIterable {
    case off, spanish = "es_ES", english = "en_US"

    var title: String {
        switch self {
        case .off: "Desactivada"
        case .spanish: "Español"
        case .english: "Inglés"
        }
    }
}

protocol TranscriptCapture: Sendable {
    func startVideo(at time: CMTime)
    func appendAudio(_ sample: CMSampleBuffer, microphone: Bool)
    func finish(on queue: DispatchQueue) async
}

@MainActor
final class LiveTranscript: ObservableObject {
    @Published var language: TranscriptLanguage = .spanish
    @Published private(set) var preparing = false
    @Published private(set) var isActive = false
    @Published private(set) var status: String?
    @Published private(set) var confirmed: [TimedText] = []
    @Published private(set) var partial: [TimedText] = []

    var isReady: Bool { model != nil }

    private var prepTask: Task<Void, Never>?
    private var model: (locale: Locale, format: AVAudioFormat)?
    private var provisional: [SpeechResult] = []
    private var storageFailed = false

    func prepare(_ language: TranscriptLanguage) {
        prepTask?.cancel()
        model = nil
        status = nil
        preparing = false
        guard language != .off else { return }
        guard #available(macOS 26.0, *), SpeechTranscriber.isAvailable else {
            status = "La transcripción local no está disponible en este Mac."
            return
        }
        preparing = true
        status = "Preparando el modelo de \(language.title.lowercased())…"
        prepTask = Task {
            do {
                let locale = Locale(identifier: language.rawValue)
                guard let supported = await SpeechTranscriber.supportedLocale(equivalentTo: locale) else {
                    throw SpeechSetupError.unsupportedLanguage
                }
                let transcriber = SpeechTranscriber(locale: supported, preset: .timeIndexedProgressiveTranscription)
                if let install = try await AssetInventory.assetInstallationRequest(supporting: [transcriber]) {
                    try await install.downloadAndInstall()
                }
                guard let format = await SpeechAnalyzer.bestAvailableAudioFormat(compatibleWith: [transcriber]) else {
                    throw SpeechSetupError.noAudioFormat
                }
                try Task.checkCancellation()
                model = (supported, format)
                status = nil
                preparing = false
            } catch {
                guard !Task.isCancelled else { return }
                status = "No se pudo preparar la transcripción. \(error.localizedDescription)"
                preparing = false
            }
        }
    }

    func begin(for files: RecordingFiles, offset: TimeInterval, reset: Bool) -> (any TranscriptCapture)? {
        if reset {
            confirmed = []
            storageFailed = false
        }
        provisional = []
        partial = []
        guard #available(macOS 26.0, *), let model else { return nil }
        status = nil
        isActive = true
        return LocalSpeechCapture(locale: model.locale, format: model.format,
                                  receive: { [weak self] result in self?.receive(result, for: files, offset: offset) },
                                  reportError: { [weak self] message in self?.status = message })
    }

    func didFinish() {
        isActive = false
        provisional = []
        partial = []
    }

    private func receive(_ result: SpeechResult, for files: RecordingFiles, offset: TimeInterval) {
        provisional.removeAll { prior in
            (prior.end > result.start && prior.start < result.end) || prior.start == result.start
        }
        if result.isFinal {
            confirmed.append(contentsOf: result.lines.map { shifted($0, by: offset) })
            if !result.lines.isEmpty || storageFailed {
                do {
                    try files.write(confirmed, to: .transcript)
                    if storageFailed { status = nil }
                    storageFailed = false
                } catch {
                    status = "No se pudo guardar la transcripción. \(error.localizedDescription)"
                    storageFailed = true
                }
            }
        } else {
            provisional.append(result)
        }
        partial = provisional.sorted { $0.start < $1.start }.flatMap(\.lines).map { shifted($0, by: offset) }
    }

    private func shifted(_ entry: TimedText, by offset: TimeInterval) -> TimedText {
        TimedText(id: entry.id, seconds: entry.seconds + offset, text: entry.text)
    }
}

private enum SpeechSetupError: LocalizedError {
    case unsupportedLanguage, noAudioFormat

    var errorDescription: String? {
        switch self {
        case .unsupportedLanguage: "Este Mac no admite el idioma seleccionado."
        case .noAudioFormat: "El modelo no proporcionó un formato de audio compatible."
        }
    }
}

private struct SpeechResult: Sendable {
    let start: TimeInterval
    let end: TimeInterval
    let isFinal: Bool
    let lines: [TimedText]

    @available(macOS 26.0, *)
    init(_ result: SpeechTranscriber.Result) {
        start = max(0, result.range.start.seconds)
        end = max(start, result.range.end.seconds)
        isFinal = result.isFinal
        let text = String(result.text.characters)
        let tokenizer = NLTokenizer(unit: .word)
        tokenizer.string = text
        let words = tokenizer.tokens(for: text.startIndex..<text.endIndex)
        var lines: [TimedText] = []
        var lineStart = text.startIndex
        var firstWord = text.startIndex
        var wordCount = 0
        for (index, word) in words.enumerated() {
            if wordCount == 0 { firstWord = word.lowerBound }
            wordCount += 1
            let next = index + 1 < words.count ? words[index + 1].lowerBound : text.endIndex
            let hasPause = text[word.upperBound..<next].contains(where: { ".!?;".contains($0) })
            let canSplit = wordCount >= 12 && words.count - index > 3
            guard canSplit || hasPause || next == text.endIndex else { continue }
            let phrase = text[lineStart..<next].trimmingCharacters(in: .whitespacesAndNewlines)
            let timestamp = AttributedString.Index(firstWord, within: result.text)
                .flatMap { result.text.runs[$0].audioTimeRange?.start.seconds }
            if !phrase.isEmpty {
                lines.append(TimedText(id: UUID(), seconds: max(start, timestamp ?? start), text: phrase))
            }
            lineStart = next
            wordCount = 0
        }
        self.lines = lines
    }
}

@available(macOS 26.0, *)
private final class LocalSpeechCapture: TranscriptCapture, @unchecked Sendable {
    // Mixer and converter are only accessed from one capture queue.
    private let mixer: TranscriptAudio
    private let analyzer: SpeechAnalyzer
    private let continuation: AsyncStream<AnalyzerInput>.Continuation
    private let work: Task<Void, Never>

    init(locale: Locale, format: AVAudioFormat,
         receive: @escaping @MainActor @Sendable (SpeechResult) -> Void,
         reportError: @escaping @MainActor @Sendable (String) -> Void) {
        let transcriber = SpeechTranscriber(locale: locale, preset: .timeIndexedProgressiveTranscription)
        let analyzer = SpeechAnalyzer(modules: [transcriber])
        self.analyzer = analyzer
        let (inputs, continuation) = AsyncStream<AnalyzerInput>.makeStream(bufferingPolicy: .bufferingNewest(120))
        self.continuation = continuation
        let mono = AVAudioFormat(standardFormatWithSampleRate: format.sampleRate, channels: 1)!
        let converter = PCMConverter(from: mono, to: format)
        var reportedDrop = false
        mixer = TranscriptAudio(sampleRate: format.sampleRate) { buffer, time in
            guard let converted = converter.convert(buffer) else { return }
            if case .dropped = continuation.yield(AnalyzerInput(buffer: converted, bufferStartTime: time)), !reportedDrop {
                reportedDrop = true
                Task { @MainActor in reportError("La transcripción omitió un tramo de audio.") }
            }
        }
        work = Task.detached {
            let results = Task {
                do {
                    for try await result in transcriber.results {
                        await receive(SpeechResult(result))
                    }
                } catch {
                    await reportError("Se interrumpió la transcripción. \(error.localizedDescription)")
                    await analyzer.cancelAndFinishNow()
                }
            }
            do {
                try await analyzer.prepareToAnalyze(in: format)
                if let end = try await analyzer.analyzeSequence(inputs) {
                    try await analyzer.finalizeAndFinish(through: end)
                } else {
                    await analyzer.cancelAndFinishNow()
                }
            } catch {
                await reportError("Se interrumpió la transcripción. \(error.localizedDescription)")
                await analyzer.cancelAndFinishNow()
            }
            await results.value
        }
    }

    func startVideo(at time: CMTime) { mixer.videoStarted(at: time) }
    func appendAudio(_ sample: CMSampleBuffer, microphone: Bool) { mixer.append(sample, microphone: microphone) }

    func finish(on queue: DispatchQueue) async {
        await withCheckedContinuation { done in
            queue.async {
                self.mixer.finish()
                self.continuation.finish()
                done.resume()
            }
        }
        let timeout = Task {
            do {
                try await Task.sleep(for: .seconds(10))
                await analyzer.cancelAndFinishNow()
            } catch {}
        }
        await work.value
        timeout.cancel()
    }
}
