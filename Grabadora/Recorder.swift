import AppKit
import AVFoundation
import ScreenCaptureKit
import SwiftUI

@MainActor
final class Recorder: ObservableObject {
    enum Phase: Equatable {
        case idle, choosingScreen, preparing, recording(Date), saving

        var isBusy: Bool { self != .idle }
    }

    @Published private(set) var phase: Phase = .idle
    @Published private(set) var message: String?
    @Published private(set) var lastFile: URL?
    @Published private(set) var lastSystemAudio: Date?
    @Published private(set) var lastMicrophoneAudio: Date?
    @Published private(set) var activeFile: URL?
    @Published private(set) var notes: [TimedText] = []
    @Published private(set) var notesError: String?
    @Published var noteDraft = ""
    let transcript = LiveTranscript()

    var isRecording: Bool {
        if case .recording = phase { return true }
        return false
    }

    var canSaveNote: Bool {
        isRecording && !noteDraft.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
    }

    let folder = URL(fileURLWithPath: NSHomeDirectory(), isDirectory: true)
        .appendingPathComponent("Movies/Grabadora", isDirectory: true)

    private struct Session {
        let id: UUID
        let stream: SCStream
        let output: SCRecordingOutput
        let delegate: CaptureDelegate
        let file: URL
        let microphoneID: String
    }

    private var session: Session?
    private var interruption: String?
    private var watchdog: Task<Void, Never>?

    private let picker = SCContentSharingPicker.shared
    private var pickerObserver: ScreenPickerObserver?

    func chooseScreen() {
        guard phase == .idle else { return }
        phase = .choosingScreen
        message = nil
        let observer = ScreenPickerObserver { [weak self] selection in
            Task { @MainActor in
                guard let self, self.phase == .choosingScreen else { return }
                switch selection {
                case .selected(let filter):
                    await self.start(filter: filter)
                case .cancelled:
                    self.endCapture()
                case .failed(let detail):
                    self.message = "No se pudo abrir el selector de pantalla. \(detail)"
                    self.endCapture()
                }
            }
        }

        var configuration = SCContentSharingPickerConfiguration()
        configuration.allowedPickerModes = [.singleDisplay]
        configuration.allowsChangingSelectedContent = false
        picker.defaultConfiguration = configuration
        picker.maximumStreamCount = 1
        pickerObserver = observer
        picker.add(observer)
        picker.isActive = true
        picker.present(using: .display)
    }

    private func start(filter: SCContentFilter) async {
        phase = .preparing
        lastSystemAudio = nil
        lastMicrophoneAudio = nil
        interruption = nil

        do {
            guard await AVCaptureDevice.requestAccess(for: .audio) else {
                throw CaptureError.microphonePermission
            }
            guard let microphone = AVCaptureDevice.default(for: .audio) else {
                throw CaptureError.noMicrophone
            }
            try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
            let formatter = DateFormatter()
            formatter.locale = Locale(identifier: "en_US_POSIX")
            formatter.dateFormat = "yyyy-MM-dd HH-mm-ss"
            let timestamp = formatter.string(from: .now)
            let file = folder.appendingPathComponent("Grabación \(timestamp)-\(UUID().uuidString.prefix(8)).mp4")
            let id = UUID()
            let delegate = CaptureDelegate { [weak self] event in
                Task { @MainActor in await self?.handle(event, sessionID: id) }
            }

            let config = SCStreamConfiguration()
            let width = Double(filter.contentRect.width) * Double(filter.pointPixelScale)
            let height = Double(filter.contentRect.height) * Double(filter.pointPixelScale)
            guard width.isFinite, height.isFinite, width > 0, height > 0 else {
                throw CaptureError.noDisplay
            }
            let scale = min(1, 1920 / width, 1080 / height)
            config.width = max(2, Int(width * scale) / 2 * 2)
            config.height = max(2, Int(height * scale) / 2 * 2)
            config.minimumFrameInterval = CMTime(value: 1, timescale: 30)
            config.capturesAudio = true
            config.captureMicrophone = true
            config.microphoneCaptureDeviceID = microphone.uniqueID

            let stream = SCStream(filter: filter, configuration: config, delegate: delegate)
            try stream.addStreamOutput(delegate, type: .audio, sampleHandlerQueue: delegate.audioQueue)
            try stream.addStreamOutput(delegate, type: .microphone, sampleHandlerQueue: delegate.audioQueue)
            if transcript.isReady {
                try stream.addStreamOutput(delegate, type: .screen, sampleHandlerQueue: delegate.audioQueue)
            }

            let outputConfig = SCRecordingOutputConfiguration()
            outputConfig.outputURL = file
            outputConfig.outputFileType = .mp4
            outputConfig.videoCodecType = .h264
            let output = SCRecordingOutput(configuration: outputConfig, delegate: delegate)
            try stream.addRecordingOutput(output)
            delegate.transcript = transcript.begin(for: RecordingFiles(video: file))
            session = Session(id: id, stream: stream, output: output, delegate: delegate, file: file,
                              microphoneID: microphone.uniqueID)
            activeFile = file
            do {
                try await stream.startCapture()
                if session?.id == id, phase == .preparing {
                    waitForCallback(id, seconds: 15, context: .preparing)
                }
            } catch {
                if session?.id == id {
                    await fail(error.localizedDescription)
                }
            }
        } catch {
            message = error.localizedDescription
            endCapture()
        }
    }

    func saveNote() {
        guard case .recording(let start) = phase, let session, canSaveNote else { return }
        let recordedSeconds = session.output.recordedDuration.seconds
        let seconds = recordedSeconds.isFinite && recordedSeconds >= 0
            ? recordedSeconds
            : max(0, Date.now.timeIntervalSince(start))
        let note = TimedText(id: UUID(), seconds: max(seconds, notes.last?.seconds ?? 0),
                                 text: noteDraft.trimmingCharacters(in: .whitespacesAndNewlines))
        let updated = notes + [note]
        do {
            try RecordingFiles(video: session.file).write(updated, to: .notes)
            notes = updated
            noteDraft = ""
            notesError = nil
        } catch {
            notesError = "No se pudo guardar la nota. \(error.localizedDescription)"
        }
    }

    func stop() async {
        guard case .recording = phase, let session else { return }
        phase = .saving
        waitForCallback(session.id, seconds: 30, context: .saving)
        do {
            try await session.stream.stopCapture()
        } catch {
            if self.session?.id == session.id {
                interruption = "La captura se interrumpió. \(error.localizedDescription)"
            }
        }
    }

    func microphoneDisconnected(_ device: AVCaptureDevice) {
        guard device.uniqueID == session?.microphoneID else { return }
        interruption = "El micrófono se desconectó durante la grabación."
        message = interruption
    }

    func openFolder() {
        do {
            try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
            NSWorkspace.shared.open(folder)
        } catch {
            message = error.localizedDescription
        }
    }

    private func handle(_ event: CaptureDelegate.Event, sessionID: UUID) async {
        guard let session, session.id == sessionID else { return }
        switch event {
        case .started:
            guard phase == .preparing else { return }
            watchdog?.cancel()
            notes = []
            notesError = nil
            noteDraft = ""
            phase = .recording(.now)
        case .finished:
            watchdog?.cancel()
            let stopStream = phase != .saving
            phase = .saving
            self.session = nil
            // An output can finish independently while the stream is still running.
            if stopStream {
                try? await session.stream.stopCapture()
            }
            await session.delegate.finishTranscript()
            transcript.didFinish()
            lastFile = session.file
            let asset = AVURLAsset(url: session.file)
            do {
                let video = try await asset.loadTracks(withMediaType: .video)
                let audio = try await asset.loadTracks(withMediaType: .audio)
                if video.isEmpty {
                    interruption = "El archivo guardado no contiene una pista de video."
                } else if audio.isEmpty {
                    interruption = "El archivo guardado no contiene una pista de audio."
                } else if lastMicrophoneAudio == nil {
                    interruption = "Se guardó el archivo, pero no se detectó audio del micrófono."
                } else if lastSystemAudio == nil && interruption == nil {
                    interruption = "Se guardó el archivo. No se detectó audio del sistema."
                }
            } catch {
                interruption = "Se guardó el archivo, pero no se pudo comprobar su contenido."
            }
            message = interruption
            endCapture()
        case .failed(let detail):
            await fail(detail)
        case .interrupted(let detail):
            phase = .saving
            interruption = "La captura se interrumpió. \(detail)"
            waitForCallback(sessionID, seconds: 5, context: .saving)
        case .audio(let source, let date):
            switch source {
            case .system: lastSystemAudio = date
            case .microphone: lastMicrophoneAudio = date
            }
        }
    }

    private func waitForCallback(_ id: UUID, seconds: Int, context: Phase) {
        watchdog?.cancel()
        watchdog = Task { [weak self] in
            do {
                try await Task.sleep(for: .seconds(seconds))
            } catch {
                return
            }
            guard let self, self.session?.id == id, self.phase == context else { return }
            await self.fail(self.interruption ?? (context == .preparing
                ? "La grabación no llegó a iniciarse."
                : "La grabación no terminó de guardarse."))
        }
    }

    private func fail(_ detail: String) async {
        guard let session else { return }
        // Detach before stopping so callbacks from this stream cannot affect the next recording.
        self.session = nil
        watchdog?.cancel()
        phase = .saving
        try? await session.stream.stopCapture()
        await session.delegate.finishTranscript()
        transcript.didFinish()
        message = detail
        if FileManager.default.fileExists(atPath: session.file.path) {
            lastFile = session.file
            message = "\(detail) Es posible que el archivo de esta sesión esté incompleto."
        }
        endCapture()
    }

    private func endCapture() {
        if let pickerObserver {
            picker.remove(pickerObserver)
        }
        pickerObserver = nil
        picker.isActive = false
        activeFile = nil
        phase = .idle
    }
}

private final class ScreenPickerObserver: NSObject, SCContentSharingPickerObserver {
    enum Selection {
        case selected(SCContentFilter), cancelled, failed(String)
    }

    private let send: (Selection) -> Void

    init(send: @escaping (Selection) -> Void) {
        self.send = send
    }

    func contentSharingPicker(_ picker: SCContentSharingPicker, didCancelFor stream: SCStream?) {
        guard stream == nil else { return }
        send(.cancelled)
    }

    func contentSharingPicker(_ picker: SCContentSharingPicker, didUpdateWith filter: SCContentFilter, for stream: SCStream?) {
        guard stream == nil else { return }
        send(.selected(filter))
    }

    func contentSharingPickerStartDidFailWithError(_ error: Error) {
        send(.failed(error.localizedDescription))
    }
}

private enum CaptureError: LocalizedError {
    case microphonePermission, noDisplay, noMicrophone

    var errorDescription: String? {
        switch self {
        case .microphonePermission:
            "Permite el micrófono en Ajustes del Sistema → Privacidad y seguridad → Micrófono."
        case .noDisplay:
            "La pantalla seleccionada ya no está disponible."
        case .noMicrophone:
            "Conecta un micrófono y configúralo como entrada de sonido en Ajustes del Sistema."
        }
    }
}

private final class CaptureDelegate: NSObject, SCRecordingOutputDelegate, SCStreamDelegate, SCStreamOutput {
    enum AudioSource: Hashable, Sendable { case system, microphone }
    enum Event: Sendable {
        case started, finished, failed(String), interrupted(String), audio(AudioSource, Date)
    }

    let audioQueue = DispatchQueue(label: "grabadora.audio-indicators")
    // Set before startCapture, then read only to forward audio until the capture ends.
    var transcript: (any TranscriptCapture)?
    private let send: @Sendable (Event) -> Void
    private var lastUpdate: [AudioSource: Date] = [:]

    init(send: @escaping @Sendable (Event) -> Void) {
        self.send = send
    }

    func recordingOutputDidStartRecording(_ recordingOutput: SCRecordingOutput) {
        send(.started)
    }

    func recordingOutputDidFinishRecording(_ recordingOutput: SCRecordingOutput) {
        send(.finished)
    }

    func recordingOutput(_ recordingOutput: SCRecordingOutput, didFailWithError error: Error) {
        send(.failed(error.localizedDescription))
    }

    func stream(_ stream: SCStream, didStopWithError error: Error) {
        send(.interrupted(error.localizedDescription))
    }

    func stream(_ stream: SCStream, didOutputSampleBuffer sampleBuffer: CMSampleBuffer, of type: SCStreamOutputType) {
        guard sampleBuffer.isValid, sampleBuffer.numSamples > 0 else { return }
        if type == .screen {
            if sampleBuffer.imageBuffer != nil {
                transcript?.startVideo(at: sampleBuffer.presentationTimeStamp)
            }
            return
        }
        transcript?.appendAudio(sampleBuffer, microphone: type == .microphone)
        let source: AudioSource = type == .microphone ? .microphone : .system
        let now = Date()
        // ScreenCaptureKit delivers both audio outputs on audioQueue.
        if let previous = lastUpdate[source], now.timeIntervalSince(previous) < 0.5 { return }
        lastUpdate[source] = now
        send(.audio(source, now))
    }

    func finishTranscript() async {
        await transcript?.finish(on: audioQueue)
    }
}
