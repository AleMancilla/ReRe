import AppKit
import AVFoundation
import SwiftUI

@main
struct GrabadoraApp: App {
    @NSApplicationDelegateAdaptor(AppDelegate.self) private var appDelegate

    var body: some Scene {
        Window("Grabadora", id: "grabadora") {
            RecorderView(recorder: appDelegate.recorder, transcript: appDelegate.recorder.transcript)
        }
        .windowResizability(.contentSize)

        Window("Notas y transcripción", id: RecordingWorkspaceView.windowID) {
            RecordingWorkspaceView(recorder: appDelegate.recorder, transcript: appDelegate.recorder.transcript)
        }
        .defaultSize(width: 480, height: 340)
        .defaultWindowPlacement { _, context in
            let bounds = context.defaultDisplay.visibleRect
            return WindowPlacement(CGPoint(x: bounds.maxX - 504, y: bounds.minY + 48),
                                   size: CGSize(width: 480, height: 340))
        }

        Window("Historial de grabaciones", id: "historial") {
            HistoryView(recorder: appDelegate.recorder)
        }
        .defaultSize(width: 1120, height: 660)

    }
}

@MainActor
final class AppDelegate: NSObject, NSApplicationDelegate {
    let recorder = Recorder()

    func applicationDidFinishLaunching(_ notification: Notification) {
        recorder.transcript.prepare(recorder.transcript.language)
    }

    func applicationShouldTerminate(_ sender: NSApplication) -> NSApplication.TerminateReply {
        guard recorder.phase.isBusy else { return .terminateNow }
        let alert = NSAlert()
        alert.messageText = "Hay una grabación en curso"
        alert.informativeText = "Detén la grabación y espera a que se guarde antes de salir."
        alert.addButton(withTitle: "Volver a Grabadora")
        alert.runModal()
        return .terminateCancel
    }

    func applicationShouldHandleReopen(_ sender: NSApplication, hasVisibleWindows: Bool) -> Bool {
        if !hasVisibleWindows {
            sender.windows.first(where: { $0.canBecomeMain })?.makeKeyAndOrderFront(nil)
        }
        return true
    }
}

struct RecorderView: View {
    @ObservedObject var recorder: Recorder
    @ObservedObject var transcript: LiveTranscript
    @Environment(\.openWindow) private var openWindow

    var body: some View {
        VStack(alignment: .leading, spacing: 20) {
            HStack {
                Text("Grabadora de pantalla")
                    .font(.title2.weight(.semibold))
                Spacer()
                if case .recording(let start) = recorder.phase {
                    TimelineView(.periodic(from: .now, by: 1)) { context in
                        Label {
                            Text(recordingTimestamp(context.date.timeIntervalSince(start)))
                                .monospacedDigit()
                        } icon: {
                            Image(systemName: "record.circle.fill")
                                .foregroundStyle(.red)
                        }
                        .accessibilityLabel("Tiempo de grabación")
                        .accessibilityValue(recordingTimestamp(context.date.timeIntervalSince(start)))
                    }
                }
            }

            TimelineView(.periodic(from: .now, by: 0.5)) { context in
                HStack(spacing: 18) {
                    audioBadge("Audio del sistema", icon: "speaker.wave.2", received: recorder.lastSystemAudio, now: context.date)
                    audioBadge("Micrófono", icon: "mic", received: recorder.lastMicrophoneAudio, now: context.date)
                }
                .accessibilityElement(children: .contain)
            }

            if #available(macOS 26, *) {
                Picker("Transcripción", selection: $transcript.language) {
                    ForEach(TranscriptLanguage.allCases, id: \.self) { language in
                        Text(language.title).tag(language)
                    }
                }
                .disabled(recorder.phase.isBusy)
                .onChange(of: transcript.language) { _, language in transcript.prepare(language) }

                if let status = transcript.status, !recorder.isRecording {
                    Text(status)
                        .font(.callout)
                        .foregroundStyle(.secondary)
                        .fixedSize(horizontal: false, vertical: true)
                }
            }

            if let message = recorder.message {
                Label(message, systemImage: "exclamationmark.circle")
                    .font(.callout)
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
                    .textSelection(.enabled)
                    .accessibilityElement(children: .combine)
            }

            Divider()

            HStack {
                Button("Abrir carpeta", systemImage: "folder") { recorder.openFolder() }
                Button("Historial", systemImage: "film") { openWindow(id: "historial") }
                Spacer()
                switch recorder.phase {
                case .idle:
                    Button("Grabar", systemImage: "record.circle") { recorder.chooseScreen() }
                        .buttonStyle(.borderedProminent)
                        .disabled(transcript.preparing)
                case .choosingScreen:
                    progress("Elige una pantalla…")
                case .preparing:
                    progress("Preparando…")
                case .recording:
                    Button("Detener", systemImage: "stop.fill") { Task { await recorder.stop() } }
                        .buttonStyle(.borderedProminent)
                        .tint(.red)
                case .saving:
                    progress("Guardando…")
                }
            }

            if recorder.isRecording {
                Button("Notas y transcripción", systemImage: "note.text") {
                    openWindow(id: RecordingWorkspaceView.windowID)
                }
                    .buttonStyle(.link)
            } else if recorder.phase == .idle, let file = recorder.lastFile {
                Button {
                    NSWorkspace.shared.activateFileViewerSelecting([file])
                } label: {
                    Label("Mostrar última grabación", systemImage: "film")
                }
                .buttonStyle(.link)
            }
        }
        .padding(24)
        .frame(width: 420)
        .onChange(of: recorder.isRecording) { _, isRecording in
            if isRecording { openWindow(id: RecordingWorkspaceView.windowID) }
        }
        .onReceive(NotificationCenter.default.publisher(for: AVCaptureDevice.wasDisconnectedNotification)
            .receive(on: RunLoop.main)) { notification in
            if let device = notification.object as? AVCaptureDevice {
                recorder.microphoneDisconnected(device)
            }
        }
    }

    private func audioBadge(_ label: String, icon: String, received: Date?, now: Date) -> some View {
        let active = recorder.phase.isBusy && received.map { now.timeIntervalSince($0) < 1.5 } == true
        return Label {
            Text(label)
        } icon: {
            Image(systemName: icon)
                .foregroundStyle(active ? Color.green : Color.secondary)
        }
        .font(.callout)
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(label)
        .accessibilityValue(active ? "Recibiendo audio" : "En espera")
        .help(active ? "Recibiendo audio" : "En espera de audio")
    }

    private func progress(_ label: String) -> some View {
        HStack(spacing: 8) {
            ProgressView().controlSize(.small)
            Text(label)
        }
    }
}
