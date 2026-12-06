import AppKit
import AVKit
import SwiftUI

struct HistoryView: View {
    @ObservedObject var recorder: Recorder
    @StateObject private var library = HistoryLibrary()

    var body: some View {
        NavigationSplitView {
            List(library.recordings, selection: $library.selectedVideo) { recording in
                Label(recording.title, systemImage: "film")
                    .lineLimit(2)
                    .help(recording.title)
                    .tag(recording.video)
            }
            .navigationSplitViewColumnWidth(min: 180, ideal: 240, max: 320)
            .toolbar {
                Button("Actualizar historial", systemImage: "arrow.clockwise", action: reload)
            }
        } detail: {
            if let selectedVideo = library.selectedVideo {
                RecordingPlayer(files: RecordingFiles(video: selectedVideo))
                    .id(selectedVideo)
            } else if let libraryError = library.error {
                ContentUnavailableView("No se pudo abrir el historial", systemImage: "exclamationmark.circle",
                                       description: Text(libraryError))
            } else if library.recordings.isEmpty {
                ContentUnavailableView("Aún no hay grabaciones", systemImage: "film")
            } else {
                ContentUnavailableView("Elige una grabación", systemImage: "film")
            }
        }
        .frame(minWidth: 760, minHeight: 360)
        .onAppear(perform: reload)
        .onChange(of: recorder.activeFile) { _, _ in reload() }
    }

    private func reload() {
        library.reload(in: recorder.folder, excluding: recorder.activeFile)
    }
}

@MainActor
private final class HistoryLibrary: ObservableObject {
    @Published private(set) var recordings: [RecordingFiles] = []
    @Published var selectedVideo: URL?
    @Published private(set) var error: String?

    func reload(in folder: URL, excluding activeFile: URL?) {
        do {
            recordings = try RecordingFiles.list(in: folder, excluding: activeFile)
            if !recordings.contains(where: { $0.video == selectedVideo }) {
                selectedVideo = recordings.first?.video
            }
            error = nil
        } catch {
            recordings = []
            selectedVideo = nil
            self.error = error.localizedDescription
        }
    }
}

private struct RecordingPlayer: View {
    let files: RecordingFiles
    @StateObject private var playback: Playback

    init(files: RecordingFiles) {
        self.files = files
        _playback = StateObject(wrappedValue: Playback(video: files.video))
    }

    var body: some View {
        HSplitView {
            VStack(alignment: .leading, spacing: 8) {
                PlayerView(player: playback.player)
                Text(recordingTimestamp(playback.seconds))
                    .monospacedDigit()
                    .foregroundStyle(.secondary)
                    .accessibilityLabel("Posición del video")
                    .accessibilityValue(recordingTimestamp(playback.seconds))
            }
            .padding(12)
            .frame(minWidth: 300)

            VStack(alignment: .leading, spacing: 10) {
                Text("Notas").font(.headline)
                if let notesError = playback.notesError {
                    Label(notesError, systemImage: "exclamationmark.circle")
                        .foregroundStyle(.secondary)
                } else if playback.notes.isEmpty {
                    Text("Esta grabación no tiene notas.")
                        .foregroundStyle(.secondary)
                } else {
                    noteList
                }
                Spacer(minLength: 0)
            }
            .padding(12)
            .frame(minWidth: 220, idealWidth: 300, alignment: .topLeading)
        }
        .onAppear {
            playback.readNotes(from: files)
            playback.observe()
        }
        .onDisappear { playback.stopObserving() }
    }

    private var noteList: some View {
        let currentNote = playback.notes.last { $0.seconds <= playback.seconds }?.id
        return ScrollViewReader { scroll in
            ScrollView {
                LazyVStack(alignment: .leading, spacing: 4) {
                    ForEach(playback.notes) { note in
                        Button {
                            playback.seek(to: note.seconds)
                        } label: {
                            NoteRow(note: note)
                                .padding(8)
                                .frame(maxWidth: .infinity, alignment: .leading)
                                .contentShape(Rectangle())
                                .background {
                                    if currentNote == note.id {
                                        RoundedRectangle(cornerRadius: 7).fill(Color.accentColor.opacity(0.14))
                                    }
                                }
                        }
                        .buttonStyle(.plain)
                        .help("Ir a \(recordingTimestamp(note.seconds))")
                        .id(note.id)
                    }
                }
            }
            .onChange(of: currentNote) { _, id in
                if let id { scroll.scrollTo(id, anchor: .center) }
            }
        }
    }
}

private struct PlayerView: NSViewRepresentable {
    let player: AVPlayer

    func makeNSView(context: Context) -> AVPlayerView {
        let view = AVPlayerView()
        view.controlsStyle = .inline
        view.player = player
        return view
    }

    func updateNSView(_ view: AVPlayerView, context: Context) {
        if view.player !== player { view.player = player }
    }

    static func dismantleNSView(_ view: AVPlayerView, coordinator: ()) {
        view.player?.pause()
        view.player = nil
    }
}

@MainActor
private final class Playback: ObservableObject {
    let player: AVPlayer
    @Published private(set) var seconds: TimeInterval = 0
    @Published private(set) var notes: [RecordingNote] = []
    @Published private(set) var notesError: String?
    private var observation: Any?

    init(video: URL) {
        player = AVPlayer(url: video)
    }

    func readNotes(from files: RecordingFiles) {
        do {
            notes = try files.readNotes()
            notesError = nil
        } catch {
            notes = []
            notesError = "No se pudieron leer las notas. \(error.localizedDescription)"
        }
    }

    func observe() {
        guard observation == nil else { return }
        observation = player.addPeriodicTimeObserver(forInterval: CMTime(value: 1, timescale: 5),
                                                       queue: .main) { [weak self] time in
            MainActor.assumeIsolated {
                guard time.seconds.isFinite else { return }
                self?.seconds = time.seconds
            }
        }
    }

    func seek(to seconds: TimeInterval) {
        guard seconds.isFinite, seconds >= 0 else { return }
        player.seek(to: CMTime(seconds: seconds, preferredTimescale: 1000),
                    toleranceBefore: .zero, toleranceAfter: .zero)
        self.seconds = seconds
    }

    func stopObserving() {
        player.pause()
        if let observation {
            player.removeTimeObserver(observation)
            self.observation = nil
        }
    }

    deinit {
        if let observation { player.removeTimeObserver(observation) }
    }
}
