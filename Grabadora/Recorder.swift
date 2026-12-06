import AppKit
import AVFoundation
import ScreenCaptureKit
import SwiftUI

@MainActor
final class Recorder: ObservableObject {
    enum Phase: Equatable {
        case idle, choosingScreen, preparing, recording(Date), pausing, paused, resuming, saving

        var isBusy: Bool { self != .idle }

        var showsControls: Bool {
            switch self {
            case .recording, .pausing, .paused, .resuming: true
            default: false
            }
        }

        var isRecording: Bool {
            if case .recording = self { return true }
            return false
        }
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
    @Published var workspaceTab: RecordingWorkspaceTab = .notes
    let transcript = LiveTranscript()

    var isRecording: Bool { phase.isRecording }
    var canTakeNotes: Bool { isRecording || phase == .paused }
    var canSaveNote: Bool { canTakeNotes && !noteDraft.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty }
    var canTogglePause: Bool { isRecording || phase == .paused }

    let folder = URL(fileURLWithPath: NSHomeDirectory(), isDirectory: true)
        .appendingPathComponent("Movies/Grabadora", isDirectory: true)

    private final class Session {
        let id: UUID
        let stream: SCStream
        let delegate: CaptureDelegate
        let file: URL
        let staging: URL
        let microphoneID: String
        var segment: Segment?
        var completed: [RecordingFragment] = []
        var segmentNumber = 0
        var elapsed = CMTime.zero
        var frozenSeconds: TimeInterval = 0
        var isFinishingSegment = false
        var interruption: String?

        init(id: UUID, stream: SCStream, delegate: CaptureDelegate, file: URL, staging: URL, microphoneID: String) {
            self.id = id
            self.stream = stream
            self.delegate = delegate
            self.file = file
            self.staging = staging
            self.microphoneID = microphoneID
        }
    }

    private final class Segment {
        let id: UUID
        let file: URL
        let output: SCRecordingOutput
        let delegate: SegmentDelegate
        var transcript: (any TranscriptCapture)?

        init(id: UUID, file: URL, output: SCRecordingOutput, delegate: SegmentDelegate) {
            self.id = id
            self.file = file
            self.output = output
            self.delegate = delegate
        }
    }

    private var session: Session?
    private var watchdog: Task<Void, Never>?
    private let picker = SCContentSharingPicker.shared
    private var pickerObserver: ScreenPickerObserver?

    func elapsed(at date: Date = .now) -> TimeInterval {
        guard let session else { return 0 }
        switch phase {
        case .recording(let start):
            let duration = session.segment?.output.recordedDuration.seconds
            let seconds = duration.flatMap { $0.isFinite && $0 >= 0 ? $0 : nil } ?? max(0, date.timeIntervalSince(start))
            return session.elapsed.seconds + seconds
        case .pausing, .saving:
            return session.frozenSeconds
        default:
            return session.elapsed.seconds
        }
    }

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

        do {
            guard await AVCaptureDevice.requestAccess(for: .audio) else {
                throw CaptureError.microphonePermission
            }
            guard let microphone = AVCaptureDevice.default(for: .audio) else {
                throw CaptureError.noMicrophone
            }
            let width = Double(filter.contentRect.width) * Double(filter.pointPixelScale)
            let height = Double(filter.contentRect.height) * Double(filter.pointPixelScale)
            guard width.isFinite, height.isFinite, width > 0, height > 0 else {
                throw CaptureError.noDisplay
            }

            let id = UUID()
            let formatter = DateFormatter()
            formatter.locale = Locale(identifier: "en_US_POSIX")
            formatter.dateFormat = "yyyy-MM-dd HH-mm-ss"
            let timestamp = formatter.string(from: .now)
            let file = folder.appendingPathComponent("Grabación \(timestamp)-\(id.uuidString.prefix(8)).mp4")
            let staging = folder.appendingPathComponent(".\(id.uuidString)", isDirectory: true)
            let delegate = CaptureDelegate { [weak self] event in
                Task { @MainActor in await self?.handleStream(event, sessionID: id) }
            }

            let config = SCStreamConfiguration()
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
            try FileManager.default.createDirectory(at: staging, withIntermediateDirectories: true)

            let capture = Session(id: id, stream: stream, delegate: delegate, file: file, staging: staging,
                                  microphoneID: microphone.uniqueID)
            session = capture
            activeFile = file
            try attachSegment(to: capture)
            if let segment = capture.segment {
                startTranscript(capture, segment: segment, isFirst: true)
            }
            watchSegment(capture, seconds: 15, failure: "La grabación no llegó a iniciarse.")
            try await stream.startCapture()
        } catch {
            if let capture = session {
                capture.interruption = error.localizedDescription
                await finishSession(capture)
            } else if phase == .preparing {
                message = error.localizedDescription
                endCapture()
            }
        }
    }

    private func attachSegment(to capture: Session) throws {
        let number = capture.segmentNumber + 1
        let id = UUID()
        let file = capture.staging.appendingPathComponent("Parte \(number).mp4")
        let delegate = SegmentDelegate { [weak self, sessionID = capture.id] event in
            Task { @MainActor in await self?.handleSegment(event, sessionID: sessionID, segmentID: id) }
        }
        let config = SCRecordingOutputConfiguration()
        config.outputURL = file
        config.outputFileType = .mp4
        config.videoCodecType = .h264
        let output = SCRecordingOutput(configuration: config, delegate: delegate)
        try capture.stream.addRecordingOutput(output)
        capture.segmentNumber = number
        capture.segment = Segment(id: id, file: file, output: output, delegate: delegate)
    }

    private func startTranscript(_ capture: Session, segment: Segment, isFirst: Bool) {
        segment.transcript = transcript.begin(for: RecordingFiles(video: capture.file),
                                              offset: capture.elapsed.seconds, reset: isFirst)
        capture.delegate.setTranscript(segment.transcript)
    }

    func saveNote() {
        guard let session, canSaveNote else { return }
        let note = TimedText(id: UUID(), seconds: max(elapsed(), notes.last?.seconds ?? 0),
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

    func togglePause() async {
        guard let capture = session else { return }
        if isRecording {
            await closeSegment(capture, next: .pausing)
        } else if phase == .paused {
            phase = .resuming
            do {
                try attachSegment(to: capture)
                watchSegment(capture, seconds: 15, failure: "La grabación no pudo reanudarse.")
            } catch {
                message = "No se pudo reanudar. \(error.localizedDescription)"
                phase = .paused
            }
        }
    }

    func stop() async {
        guard phase.showsControls, let capture = session else { return }
        if phase == .pausing {
            // The previous output is already closing. Its completion will save the session.
            phase = .saving
        } else if capture.segment == nil {
            await finishSession(capture)
        } else {
            await closeSegment(capture, next: .saving)
        }
    }

    private func closeSegment(_ capture: Session, next: Phase) async {
        guard let segment = capture.segment else { return }
        capture.frozenSeconds = elapsed()
        phase = next
        do {
            try capture.stream.removeRecordingOutput(segment.output)
            capture.delegate.setTranscript(nil)
            watchSegment(capture, seconds: 20, failure: "Un fragmento no terminó de guardarse.")
        } catch {
            capture.interruption = "Se interrumpió la grabación. \(error.localizedDescription)"
            await finishSession(capture)
        }
    }

    func microphoneDisconnected(_ device: AVCaptureDevice) {
        guard let session, device.uniqueID == session.microphoneID else { return }
        session.interruption = "El micrófono se desconectó durante la grabación."
        message = session.interruption
    }

    func openFolder() {
        do {
            try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
            NSWorkspace.shared.open(folder)
        } catch {
            message = error.localizedDescription
        }
    }

    private func handleSegment(_ event: SegmentDelegate.Event, sessionID: UUID, segmentID: UUID) async {
        guard let capture = session, capture.id == sessionID, let segment = capture.segment,
              segment.id == segmentID else { return }
        switch event {
        case .started:
            guard phase == .preparing || phase == .resuming else { return }
            watchdog?.cancel()
            if phase == .preparing {
                notes = []
                notesError = nil
                noteDraft = ""
                workspaceTab = .notes
            } else {
                startTranscript(capture, segment: segment, isFirst: false)
            }
            phase = .recording(.now)
        case .finished:
            watchdog?.cancel()
            if phase != .pausing && phase != .saving {
                capture.frozenSeconds = elapsed()
                phase = .saving
            }
            capture.segment = nil
            capture.isFinishingSegment = true
            capture.delegate.setTranscript(nil)
            await completeSegment(segment, in: capture)
            capture.isFinishingSegment = false
            if phase == .pausing {
                phase = .paused
            } else {
                await finishSession(capture)
            }
        case .failed(let detail):
            capture.interruption = detail
            await finishSession(capture)
        }
    }

    private func handleStream(_ event: CaptureDelegate.Event, sessionID: UUID) async {
        guard let capture = session, capture.id == sessionID else { return }
        switch event {
        case .interrupted(let detail):
            capture.frozenSeconds = elapsed()
            capture.interruption = "La captura se interrumpió. \(detail)"
            phase = .saving
            if capture.segment != nil {
                watchSegment(capture, seconds: 5, failure: capture.interruption ?? detail)
            } else if !capture.isFinishingSegment {
                await finishSession(capture)
            }
        case .audio(let source, let date):
            guard isRecording else { return }
            switch source {
            case .system: lastSystemAudio = date
            case .microphone: lastMicrophoneAudio = date
            }
        }
    }

    private func watchSegment(_ capture: Session, seconds: Int, failure: String) {
        watchdog?.cancel()
        let sessionID = capture.id
        let segmentID = capture.segment?.id
        watchdog = Task { [weak self] in
            do {
                try await Task.sleep(for: .seconds(seconds))
            } catch { return }
            guard let self, let current = self.session, current.id == sessionID,
                  current.segment?.id == segmentID else { return }
            current.interruption = current.interruption ?? failure
            await self.finishSession(current)
        }
    }

    private func completeSegment(_ segment: Segment, in capture: Session) async {
        await segment.transcript?.finish(on: capture.delegate.audioQueue)
        transcript.didFinish()
        if let fragment = await RecordingFragment.open(segment.file) {
            capture.elapsed = capture.elapsed + fragment.duration
            capture.completed.append(fragment)
        } else if segment.output.recordedFileSize > 0 {
            capture.interruption = capture.interruption ?? "Un fragmento de la grabación no se pudo leer."
        }
    }

    private func finishSession(_ capture: Session) async {
        guard session === capture else { return }
        session = nil
        watchdog?.cancel()
        phase = .saving
        capture.delegate.setTranscript(nil)
        try? await capture.stream.stopCapture()
        if let segment = capture.segment {
            await completeSegment(segment, in: capture)
        }
        do {
            try await RecordingFragment.save(capture.completed, staging: capture.staging, to: capture.file)
            lastFile = capture.file
            // Only discard input fragments after a playable final file has been published.
            if capture.completed.count == capture.segmentNumber || capture.interruption == nil {
                try? FileManager.default.removeItem(at: capture.staging)
            }
            message = capture.interruption
            if capture.completed.count < capture.segmentNumber, capture.interruption != nil {
                message = recoveryMessage(capture)
            } else if !capture.completed.contains(where: \.hasAudio) && message == nil {
                message = "El video guardado no contiene una pista de audio."
            } else if lastMicrophoneAudio == nil && message == nil {
                message = "Se guardó el video, pero no se detectó audio del micrófono."
            } else if lastSystemAudio == nil && message == nil {
                message = "Se guardó el video. No se detectó audio del sistema."
            }
        } catch {
            capture.interruption = capture.interruption ?? error.localizedDescription
            message = recoveryMessage(capture)
        }
        endCapture()
    }

    private func recoveryMessage(_ capture: Session) -> String {
        let detail = capture.interruption ?? "No se pudo terminar la grabación."
        guard let entries = try? FileManager.default.contentsOfDirectory(at: capture.staging,
                                                                       includingPropertiesForKeys: nil),
              !entries.isEmpty else {
            try? FileManager.default.removeItem(at: capture.staging)
            return detail
        }
        let recovery = folder.appendingPathComponent("Fragmentos - \(capture.file.deletingPathExtension().lastPathComponent)",
                                                     isDirectory: true)
        do {
            try FileManager.default.moveItem(at: capture.staging, to: recovery)
            return "\(detail) Las partes recuperables están en «\(recovery.lastPathComponent)»."
        } catch {
            return "\(detail) Las partes recuperables están en la carpeta oculta \(capture.staging.lastPathComponent)."
        }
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


private final class SegmentDelegate: NSObject, SCRecordingOutputDelegate {
    enum Event: Sendable {
        case started, finished, failed(String)
    }

    private let send: @Sendable (Event) -> Void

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
}

private final class CaptureDelegate: NSObject, SCStreamDelegate, SCStreamOutput {
    enum AudioSource: Hashable, Sendable { case system, microphone }
    enum Event: Sendable { case interrupted(String), audio(AudioSource, Date) }

    let audioQueue = DispatchQueue(label: "grabadora.audio-indicators")
    private var transcript: (any TranscriptCapture)?
    private var lastUpdate: [AudioSource: Date] = [:]
    private let send: @Sendable (Event) -> Void

    init(send: @escaping @Sendable (Event) -> Void) {
        self.send = send
    }

    func setTranscript(_ transcript: (any TranscriptCapture)?) {
        audioQueue.async { self.transcript = transcript }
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
}
