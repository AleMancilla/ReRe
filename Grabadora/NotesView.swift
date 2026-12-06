import SwiftUI

enum RecordingWorkspaceTab: String, CaseIterable {
    case notes = "Notas"
    case transcript = "Transcripción"
}

struct RecordingWorkspaceView: View {
    static let windowID = "notas"

    @ObservedObject var recorder: Recorder
    let transcript: LiveTranscript

    var body: some View {
        VStack(spacing: 0) {
            Picker("Contenido de la grabación en vivo", selection: $recorder.workspaceTab) {
                ForEach(RecordingWorkspaceTab.allCases, id: \.self) { tab in
                    Text(tab.rawValue).tag(tab)
                }
            }
            .pickerStyle(.segmented)
            .labelsHidden()
            .padding(.horizontal, 16)
            .padding(.top, 12)

            switch recorder.workspaceTab {
            case .notes:
                NotesView(recorder: recorder)
            case .transcript:
                TranscriptView(transcript: transcript)
            }
        }
    }
}

struct NotesView: View {
    @ObservedObject var recorder: Recorder
    @FocusState private var editorFocused: Bool

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            if !recorder.canTakeNotes {
                Text("Las notas se agregan durante la grabación.")
                    .foregroundStyle(.secondary)
            }

            ScrollViewReader { scroll in
                ScrollView {
                    LazyVStack(alignment: .leading, spacing: 12) {
                        ForEach(recorder.notes) { note in
                            TimedTextRow(entry: note)
                                .textSelection(.enabled)
                                .id(note.id)
                        }
                    }
                    .frame(maxWidth: .infinity, alignment: .leading)
                }
                .overlay {
                    if recorder.notes.isEmpty {
                        Text("Aún no hay notas")
                            .foregroundStyle(.secondary)
                    }
                }
                .onChange(of: recorder.notes.last?.id, initial: true) { _, id in
                    if let id { scroll.scrollTo(id, anchor: .bottom) }
                }
            }

            if let error = recorder.notesError {
                Label(error, systemImage: "exclamationmark.circle")
                    .font(.callout)
                    .foregroundStyle(.secondary)
            }

            HStack {
                TextField("Escribe una nota y pulsa Enter", text: $recorder.noteDraft)
                    .disabled(!recorder.canTakeNotes)
                    .focused($editorFocused)
                    .onSubmit(save)
                Button("Guardar", action: save)
                    .disabled(!recorder.canSaveNote)
            }
        }
        .padding(16)
        .frame(minWidth: 360, minHeight: 220)
        .onChange(of: recorder.canTakeNotes, initial: true) { _, canTakeNotes in
            editorFocused = canTakeNotes
        }
    }

    private func save() {
        recorder.saveNote()
        editorFocused = recorder.canTakeNotes
    }
}

struct TimedTextRow: View {
    let entry: TimedText

    var body: some View {
        HStack(alignment: .firstTextBaseline, spacing: 10) {
            Text(recordingTimestamp(entry.seconds))
                .monospacedDigit()
                .foregroundStyle(.secondary)
            Text(entry.text)
                .frame(maxWidth: .infinity, alignment: .leading)
        }
    }
}
