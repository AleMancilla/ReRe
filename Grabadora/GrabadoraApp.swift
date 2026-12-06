import AppKit
import AVFoundation
import SwiftUI

@main
struct GrabadoraApp: App {
    @NSApplicationDelegateAdaptor(AppDelegate.self) private var appDelegate

    var body: some Scene {
        Window("Grabadora", id: "grabadora") {
            RecorderView(recorder: appDelegate.recorder, transcript: appDelegate.recorder.transcript,
                         windows: appDelegate.windows)
                .background(RecordingWindowRegistration { appDelegate.windows.mainWindow = $0 })
        }
        .windowResizability(.contentSize)

        Window("Notas y transcripción", id: RecordingWorkspaceView.windowID) {
            RecordingWorkspaceView(recorder: appDelegate.recorder, transcript: appDelegate.recorder.transcript)
                .background(RecordingWindowRegistration { appDelegate.windows.workspaceWindow = $0 })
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
    lazy var windows = RecordingWindows(recorder: recorder)

    func applicationDidFinishLaunching(_ notification: Notification) {
        _ = windows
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
        if let mainWindow = windows.mainWindow, mainWindow.isMiniaturized {
            mainWindow.deminiaturize(nil)
        } else if !hasVisibleWindows {
            sender.windows.first(where: { $0.canBecomeMain })?.makeKeyAndOrderFront(nil)
        }
        return true
    }
}

struct RecorderView: View {
    @ObservedObject var recorder: Recorder
    @ObservedObject var transcript: LiveTranscript
    let windows: RecordingWindows
    @Environment(\.openWindow) private var openWindow

    var body: some View {
        VStack(alignment: .leading, spacing: 20) {
            HStack {
                Text("Grabadora de pantalla")
                    .font(.title2.weight(.semibold))
                Spacer()
                if recorder.phase.showsControls {
                    TimelineView(.periodic(from: .now, by: 0.5)) { context in
                        Label {
                            Text(recordingTimestamp(recorder.elapsed(at: context.date)))
                                .monospacedDigit()
                        } icon: {
                            Image(systemName: recorder.isRecording ? "record.circle.fill" : "pause.circle.fill")
                                .foregroundStyle(recorder.isRecording ? .red : .orange)
                        }
                        .accessibilityLabel("Tiempo de grabación")
                        .accessibilityValue(recordingTimestamp(recorder.elapsed(at: context.date)))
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
                case .recording, .paused:
                    Button("Detener", systemImage: "stop.fill") { Task { await recorder.stop() } }
                        .buttonStyle(.borderedProminent)
                        .tint(.red)
                case .pausing:
                    progress("Pausando…")
                case .resuming:
                    progress("Reanudando…")
                case .saving:
                    progress("Guardando…")
                }
            }

            if recorder.phase.showsControls {
                Button("Notas y transcripción", systemImage: "note.text") {
                    windows.openWorkspace(recorder.workspaceTab)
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
        .onAppear {
            let open = openWindow
            windows.openWorkspaceWindow = { open(id: RecordingWorkspaceView.windowID) }
        }
        .onReceive(NotificationCenter.default.publisher(for: AVCaptureDevice.wasDisconnectedNotification)
            .receive(on: RunLoop.main)) { notification in
            if let device = notification.object as? AVCaptureDevice {
                recorder.microphoneDisconnected(device)
            }
        }
    }

    private func audioBadge(_ label: String, icon: String, received: Date?, now: Date) -> some View {
        let active = recorder.isRecording && received.map { now.timeIntervalSince($0) < 1.5 } == true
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
