import SwiftUI

struct TranscriptView: View {
    @ObservedObject var transcript: LiveTranscript

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            if let status = transcript.status {
                Text(status)
                    .font(.callout)
                    .foregroundStyle(.secondary)
            }
            ScrollViewReader { scroll in
                ScrollView {
                    LazyVStack(alignment: .leading, spacing: 12) {
                        ForEach(transcript.confirmed) { entry in
                            TimedTextRow(entry: entry)
                                .textSelection(.enabled)
                                .id(entry.id)
                        }
                        ForEach(transcript.partial) { entry in
                            Text(entry.text)
                                .foregroundStyle(.secondary)
                                .id(entry.id)
                        }
                    }
                    .frame(maxWidth: .infinity, alignment: .leading)
                }
                .overlay {
                    if transcript.confirmed.isEmpty && transcript.partial.isEmpty && transcript.status == nil {
                        Text(emptyMessage)
                            .foregroundStyle(.secondary)
                    }
                }
                .onChange(of: transcript.partial.last?.id ?? transcript.confirmed.last?.id, initial: true) { _, id in
                    if let id { scroll.scrollTo(id, anchor: .bottom) }
                }
            }
        }
        .padding(16)
        .frame(minWidth: 360, minHeight: 220)
    }

    private var emptyMessage: String {
        if transcript.isActive { return "Esperando voz…" }
        if transcript.language == .off { return "La transcripción está desactivada." }
        return "Aún no hay transcripción"
    }
}
