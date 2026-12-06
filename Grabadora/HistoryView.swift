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
        .frame(minWidth: 800, minHeight: 400)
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

private enum RecordingTab: String, CaseIterable {
    case notes = "Notas"
    case transcript = "Transcripción"
    case report = "Informe"

    var textTrack: RecordingFiles.TextTrack? {
        switch self {
        case .notes: .notes
        case .transcript: .transcript
        case .report: nil
        }
    }
}

private struct RecordingPlayer: View {
    let files: RecordingFiles
    @StateObject private var playback: Playback
    @StateObject private var reports: ReportController

    init(files: RecordingFiles) {
        self.files = files
        _playback = StateObject(wrappedValue: Playback(video: files.video))
        _reports = StateObject(wrappedValue: ReportController(files: files))
    }

    var body: some View {
        HSplitView {
            if playback.tab != .report || playback.videoBesideReport {
                VStack(alignment: .leading, spacing: 8) {
                    PlayerView(player: playback.player)
                    Text(recordingTimestamp(playback.seconds))
                        .monospacedDigit()
                        .foregroundStyle(.secondary)
                        .accessibilityLabel("Posición del video")
                        .accessibilityValue(recordingTimestamp(playback.seconds))
                }
                .padding(12)
                .frame(minWidth: 300, idealWidth: playback.tab == .report ? 340 : 480)
            }

            VStack(alignment: .leading, spacing: 10) {
                Picker("Contenido de la grabación", selection: $playback.tab) {
                    ForEach(RecordingTab.allCases, id: \.self) { tab in Text(tab.rawValue).tag(tab) }
                }
                .pickerStyle(.segmented)
                .labelsHidden()
                if let track = playback.tab.textTrack {
                    if let error = playback.textError {
                        Label(error, systemImage: "exclamationmark.circle")
                            .foregroundStyle(.secondary)
                    } else if playback.entries.isEmpty {
                        Text(track.emptyMessage)
                            .foregroundStyle(.secondary)
                    } else {
                        textList
                    }
                } else {
                    ReportView(controller: reports, showsVideo: playback.videoBesideReport,
                               toggleVideo: { playback.videoBesideReport.toggle() }, seek: { seconds in
                        playback.videoBesideReport = true
                        playback.seek(to: seconds)
                    })
                }
                if playback.tab != .report {
                    Spacer(minLength: 0)
                }
            }
            .frame(maxWidth: playback.tab == .report ? 680 : .infinity)
            .padding(12)
            .frame(minWidth: 280, idealWidth: playback.tab == .report ? 490 : 320, alignment: .topLeading)
            .frame(maxWidth: .infinity, alignment: playback.tab == .report ? .top : .topLeading)
        }
        .onAppear {
            loadText()
            playback.observe()
        }
        .onChange(of: playback.tab) { _, _ in loadText() }
        .onDisappear { playback.stopObserving() }
    }

    private func loadText() {
        if let track = playback.tab.textTrack {
            playback.readText(from: files, track: track)
        }
    }

    private var textList: some View {
        let currentEntry = playback.entries.last { $0.seconds <= playback.seconds }?.id
        return ScrollViewReader { scroll in
            ScrollView {
                LazyVStack(alignment: .leading, spacing: 4) {
                    ForEach(playback.entries) { entry in
                        Button {
                            playback.seek(to: entry.seconds)
                        } label: {
                            TimedTextRow(entry: entry)
                                .padding(8)
                                .frame(maxWidth: .infinity, alignment: .leading)
                                .contentShape(Rectangle())
                                .background {
                                    if currentEntry == entry.id {
                                        RoundedRectangle(cornerRadius: 7).fill(Color.accentColor.opacity(0.14))
                                    }
                                }
                        }
                        .buttonStyle(.plain)
                        .help("Ir a \(recordingTimestamp(entry.seconds))")
                        .id(entry.id)
                    }
                }
            }
            .onChange(of: currentEntry) { _, id in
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
    @Published var tab: RecordingTab = .notes
    @Published var videoBesideReport = false
    @Published private(set) var entries: [TimedText] = []
    @Published private(set) var textError: String?
    private var observation: Any?

    init(video: URL) {
        player = AVPlayer(url: video)
    }

    func readText(from files: RecordingFiles, track: RecordingFiles.TextTrack) {
        do {
            entries = try files.read(track)
            textError = nil
        } catch {
            entries = []
            textError = "No se pudo leer el texto guardado. \(error.localizedDescription)"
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
