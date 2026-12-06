import AppKit
import AVKit
import SwiftUI

struct HistoryView: View {
    @ObservedObject var recorder: Recorder
    @StateObject private var library = HistoryLibrary()

    var body: some View {
        NavigationSplitView {
            VStack(alignment: .leading, spacing: 0) {
                searchField
                if library.isSearching {
                    searchResults
                } else {
                    List(library.recordings, selection: $library.selectedVideo) { recording in
                        Label(recording.title, systemImage: "film")
                            .lineLimit(2)
                            .help(recording.title)
                            .tag(recording.video)
                            .contextMenu {
                                renameButton(for: recording)
                            }
                    }
                }
            }
            .navigationSplitViewColumnWidth(min: 208, ideal: 270, max: 390)
            .toolbar {
                Button("Actualizar historial", systemImage: "arrow.clockwise", action: reload)
                Button("Renombrar reunión", systemImage: "pencil") {
                    if let recording = library.selectedRecording { library.beginRename(recording) }
                }
                .help("Renombrar reunión")
                .disabled(library.selectedRecording == nil)
            }
        } detail: {
            if let recording = library.selectedRecording {
                RecordingPlayer(files: recording, reveal: library.reveal(for: recording.video))
                    .id(recording.video)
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
        .sheet(item: $library.renameDraft) { draft in
            RenameMeetingView(draft: draft) { title in
                try library.rename(draft.recording, to: title)
            }
        }
        .onAppear(perform: reload)
        .onChange(of: recorder.activeFile) { _, _ in reload() }
        .onReceive(NotificationCenter.default.publisher(for: RecordingFiles.reportDidSave).receive(on: RunLoop.main)) { _ in
            library.refreshSearch()
        }
        .task(id: library.request) { [request = library.request] in
            await library.search(request)
        }
    }

    private var searchField: some View {
        HStack(spacing: 7) {
            Image(systemName: "magnifyingglass")
                .foregroundStyle(.secondary)
                .accessibilityHidden(true)
            TextField("Buscar texto", text: $library.query)
                .textFieldStyle(.plain)
                .accessibilityLabel("Buscar en el historial")
            if !library.query.isEmpty {
                Button("Limpiar búsqueda", systemImage: "xmark.circle.fill") { library.query = "" }
                    .labelStyle(.iconOnly)
                    .buttonStyle(.borderless)
                    .foregroundStyle(.secondary)
            }
        }
        .padding(8)
        .background(.quaternary.opacity(0.55), in: RoundedRectangle(cornerRadius: 7))
        .padding(10)
    }

    @ViewBuilder
    private var searchResults: some View {
        Picker("Buscar en", selection: $library.scope) {
            ForEach(RecordingSearchScope.allCases, id: \.self) { scope in
                Text(scope.rawValue).tag(scope)
            }
        }
        .padding(.horizontal, 10)
        .padding(.bottom, 8)

        let results = library.results
        if library.waitingForResults {
            ProgressView("Buscando…")
                .controlSize(.small)
                .padding(12)
            Spacer()
        } else if results.hits.isEmpty {
            Text("Sin coincidencias")
                .foregroundStyle(.secondary)
                .padding(12)
            Spacer()
        } else {
            List(results.hits) { hit in
                Button {
                    library.open(hit)
                } label: {
                    SearchResultRow(hit: hit)
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .contextMenu {
                    renameButton(for: hit.files)
                }
                .listRowBackground(
                    library.selectedHit?.hit.id == hit.id && library.selectedVideo == hit.files.video
                        ? Color.accentColor.opacity(0.15) : Color.clear
                )
            }
            .listStyle(.sidebar)
        }
        if results.unreadableFiles > 0 {
            Text(results.unreadableFiles == 1
                 ? "No se pudo leer 1 archivo de texto."
                 : "No se pudieron leer \(results.unreadableFiles) archivos de texto.")
                .font(.caption)
                .foregroundStyle(.secondary)
                .padding(10)
        }
    }

    private func reload() {
        library.reload(in: recorder.folder, excluding: recorder.activeFile)
    }

    private func renameButton(for recording: RecordingFiles) -> some View {
        Button("Renombrar…", systemImage: "pencil") { library.beginRename(recording) }
    }
}

@MainActor
private final class RenameMeetingDraft: ObservableObject, Identifiable {
    let recording: RecordingFiles
    @Published var name: String
    @Published var error: String?

    init(recording: RecordingFiles) {
        self.recording = recording
        name = recording.title
    }
}

private struct RenameMeetingView: View {
    @ObservedObject var draft: RenameMeetingDraft
    let save: (String) throws -> Void
    @Environment(\.dismiss) private var dismiss
    @FocusState private var nameIsFocused: Bool

    private var trimmedName: String { draft.name.trimmingCharacters(in: .whitespacesAndNewlines) }

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            Text("Renombrar reunión").font(.headline)
            TextField("Nombre de la reunión", text: $draft.name)
                .textFieldStyle(.roundedBorder)
                .focused($nameIsFocused)
            if let error = draft.error {
                Label(error, systemImage: "exclamationmark.circle")
                    .foregroundStyle(.red)
            }
            HStack {
                Button("Usar nombre predeterminado") { draft.name = draft.recording.defaultTitle }
                    .disabled(draft.name == draft.recording.defaultTitle)
                Spacer()
                Button("Cancelar") { dismiss() }
                    .keyboardShortcut(.cancelAction)
                Button("Guardar", action: commitName)
                    .keyboardShortcut(.defaultAction)
                    .disabled(trimmedName.isEmpty || trimmedName == draft.recording.title)
            }
        }
        .padding(20)
        .frame(width: 460)
        .onAppear { nameIsFocused = true }
    }

    private func commitName() {
        do {
            try save(trimmedName)
            dismiss()
        } catch {
            draft.error = "No se pudo guardar el nombre. \(error.localizedDescription)"
        }
    }
}

private struct SearchResultRow: View {
    let hit: RecordingSearchHit

    var body: some View {
        VStack(alignment: .leading, spacing: 4) {
            Text(hit.files.title)
                .font(.caption.weight(.semibold))
                .lineLimit(1)
                .help(hit.files.title)
            Text(preview)
                .font(.callout)
                .lineLimit(3)
            HStack(spacing: 5) {
                Text(hit.destination.label)
                if let seconds = hit.seconds {
                    Text("·")
                    Text(recordingTimestamp(seconds)).monospacedDigit()
                }
            }
            .font(.caption)
            .foregroundStyle(.secondary)
            .fixedSize(horizontal: false, vertical: true)
        }
        .padding(.vertical, 5)
    }

    private var preview: AttributedString {
        var text = AttributedString(hit.snippet.prefix)
        var emphasis = AttributedString(hit.snippet.match)
        emphasis.inlinePresentationIntent = .stronglyEmphasized
        text += emphasis
        text += AttributedString(hit.snippet.suffix)
        return text
    }
}

struct HistorySearchReveal: Identifiable {
    let id = UUID()
    let hit: RecordingSearchHit

    func textEntry(in track: RecordingFiles.TextTrack?) -> UUID? {
        guard case .text(let matchingTrack, let entry) = hit.destination, matchingTrack == track else { return nil }
        return entry
    }

    func reportItem(in selection: ReportSelection) -> UUID? {
        guard case .report(let matchingSelection, let item) = hit.destination,
              matchingSelection == selection else { return nil }
        return item
    }
}

@MainActor
private final class HistoryLibrary: ObservableObject {
    struct Request: Equatable {
        let query: String
        let scope: RecordingSearchScope
        let revision: Int
    }

    @Published private(set) var recordings: [RecordingFiles] = []
    @Published var selectedVideo: URL?
    @Published var renameDraft: RenameMeetingDraft?
    @Published private(set) var error: String?
    @Published var query = ""
    @Published var scope: RecordingSearchScope = .all
    @Published private(set) var selectedHit: HistorySearchReveal?
    @Published private var revision = 0
    @Published private var completed: Request?
    @Published private var matches = RecordingSearch.Result()

    var request: Request {
        Request(query: query.trimmingCharacters(in: .whitespacesAndNewlines), scope: scope, revision: revision)
    }

    var isSearching: Bool { !request.query.isEmpty }
    var waitingForResults: Bool { completed != request }
    var results: RecordingSearch.Result { waitingForResults ? RecordingSearch.Result() : matches }
    var selectedRecording: RecordingFiles? { recordings.first { $0.video == selectedVideo } }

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
        refreshSearch()
    }

    func beginRename(_ recording: RecordingFiles) {
        renameDraft = RenameMeetingDraft(recording: recording)
    }

    func rename(_ recording: RecordingFiles, to title: String) throws {
        guard let index = recordings.firstIndex(where: { $0.video == recording.video }) else {
            throw CocoaError(.fileNoSuchFile)
        }
        recordings[index] = try recording.saveTitle(title)
        refreshSearch()
    }

    func refreshSearch() {
        revision += 1
    }

    func open(_ hit: RecordingSearchHit) {
        selectedVideo = hit.files.video
        selectedHit = HistorySearchReveal(hit: hit)
    }

    func reveal(for video: URL) -> HistorySearchReveal? {
        selectedHit?.hit.files.video == video ? selectedHit : nil
    }

    func search(_ request: Request) async {
        guard !request.query.isEmpty else {
            matches = RecordingSearch.Result()
            completed = nil
            selectedHit = nil
            return
        }
        do {
            try await Task.sleep(for: .milliseconds(170))
            let recordings = recordings
            let search = RecordingSearch(query: request.query, scope: request.scope)
            let job = Task.detached(priority: .userInitiated) { try search.run(in: recordings) }
            let matches = try await withTaskCancellationHandler {
                try await job.value
            } onCancel: {
                job.cancel()
            }
            guard !Task.isCancelled, self.request == request else { return }
            self.matches = matches
            completed = request
        } catch {
            // Changing the query or closing the window cancels the current scan.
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
    let reveal: HistorySearchReveal?
    @StateObject private var playback: Playback
    @StateObject private var reports: ReportController

    init(files: RecordingFiles, reveal: HistorySearchReveal?) {
        self.files = files
        self.reveal = reveal
        _playback = StateObject(wrappedValue: Playback(video: files.video))
        _reports = StateObject(wrappedValue: ReportController(files: files))
    }

    var body: some View {
        GeometryReader { geometry in
            let availableWidth = max(0, geometry.size.width - 1)
            let videoWidth = boundedVideoWidth(availableWidth * playback.videoWidthFraction, in: availableWidth)
            HStack(spacing: 0) {
                if showsVideo {
                    videoPane.frame(width: videoWidth)
                    videoDivider(width: videoWidth, availableWidth: availableWidth)
                }
                contentPane.frame(width: showsVideo ? availableWidth - videoWidth : geometry.size.width)
            }
            .coordinateSpace(.named("recordingDetail"))
        }
        .onAppear {
            loadText()
            playback.observe()
        }
        .onChange(of: playback.tab) { _, _ in loadText() }
        .task(id: reveal?.id) {
            if let reveal { open(reveal.hit) }
        }
        .onDisappear { playback.stopObserving() }
    }

    private var showsVideo: Bool { playback.tab != .report || playback.videoBesideReport }

    private var videoPane: some View {
        VStack(alignment: .leading, spacing: 8) {
            PlayerView(player: playback.player)
            Text(recordingTimestamp(playback.seconds))
                .monospacedDigit()
                .foregroundStyle(.secondary)
                .accessibilityLabel("Posición del video")
                .accessibilityValue(recordingTimestamp(playback.seconds))
        }
        .padding(12)
    }

    private var contentPane: some View {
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
                Spacer(minLength: 0)
            } else {
                ReportView(controller: reports, reveal: reveal, showsVideo: playback.videoBesideReport,
                           toggleVideo: { playback.videoBesideReport.toggle() }, seek: { seconds in
                    playback.videoBesideReport = true
                    playback.seek(to: seconds)
                })
            }
        }
        .frame(maxWidth: playback.tab == .report ? 680 : .infinity, alignment: .leading)
        .padding(12)
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: playback.tab == .report ? .top : .topLeading)
    }

    private func videoDivider(width: CGFloat, availableWidth: CGFloat) -> some View {
        let fraction = availableWidth > 0 ? width / availableWidth : 0
        return Divider()
            .frame(width: 1)
            .overlay {
                Color.clear.frame(width: 9)
                    .contentShape(Rectangle())
                    .pointerStyle(.columnResize)
                    .gesture(DragGesture(minimumDistance: 1, coordinateSpace: .named("recordingDetail"))
                        .onChanged { resizeVideo(to: $0.location.x, in: availableWidth) })
            }
            .accessibilityElement(children: .ignore)
            .accessibilityLabel("Ancho del video")
            .accessibilityValue(Double(fraction).formatted(.percent.precision(.fractionLength(0))))
            .accessibilityAdjustableAction { direction in
                switch direction {
                case .increment: resizeVideo(to: width + availableWidth * 0.05, in: availableWidth)
                case .decrement: resizeVideo(to: width - availableWidth * 0.05, in: availableWidth)
                @unknown default: break
                }
            }
    }

    private func boundedVideoWidth(_ width: CGFloat, in availableWidth: CGFloat) -> CGFloat {
        let minimumVideo = min(300, availableWidth / 2)
        let minimumContent = min(280, availableWidth / 2)
        return min(max(width, minimumVideo), availableWidth - minimumContent)
    }

    private func resizeVideo(to width: CGFloat, in availableWidth: CGFloat) {
        guard availableWidth > 0 else { return }
        playback.videoWidthFraction = boundedVideoWidth(width, in: availableWidth) / availableWidth
    }

    private func open(_ hit: RecordingSearchHit) {
        switch hit.destination {
        case .text(let track, _):
            playback.tab = track == .notes ? .notes : .transcript
        case .report(let selection, _):
            reports.model = selection.model
            reports.format = selection.format
            playback.tab = .report
            playback.videoBesideReport = hit.seconds != nil
        }
        if let seconds = hit.seconds { playback.seek(to: seconds) }
    }

    private func loadText() {
        if let track = playback.tab.textTrack {
            playback.readText(from: files, track: track)
        }
    }

    private var textList: some View {
        let currentEntry = playback.entries.last { $0.seconds <= playback.seconds }?.id
        let searchEntry = reveal?.textEntry(in: playback.tab.textTrack)
        let visibleMatch = playback.entries.first { $0.id == searchEntry }?.id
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
                                    if currentEntry == entry.id || visibleMatch == entry.id {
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
            .task(id: visibleMatch == nil ? nil : reveal?.id) {
                guard let visibleMatch else { return }
                await Task.yield()
                guard !Task.isCancelled else { return }
                scroll.scrollTo(visibleMatch, anchor: .center)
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
    @Published var videoWidthFraction: CGFloat = 0.6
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
