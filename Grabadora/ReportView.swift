import AppKit
import SwiftUI

struct ReportView: View {
    @ObservedObject var controller: ReportController
    let reveal: HistorySearchReveal?
    let showsVideo: Bool
    let toggleVideo: () -> Void
    let seek: (TimeInterval) -> Void

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            ViewThatFits(in: .horizontal) {
                HStack(spacing: 14) {
                    models.fixedSize()
                    Spacer(minLength: 0)
                    reportTools.fixedSize()
                }
                VStack(alignment: .leading, spacing: 8) {
                    models
                    reportTools
                }
            }

            controls

            if let message = controller.message {
                Label(message, systemImage: "exclamationmark.circle")
                    .font(.callout)
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            }

            if let report = controller.report {
                document(report)
            } else {
                Spacer(minLength: 0)
            }
        }
        .task(id: controller.selection) { controller.loadSavedReport() }
        .task { await controller.checkOllama() }
    }

    private var models: some View {
        Picker("Modelo del informe", selection: $controller.model) {
            ForEach(ReportModel.allCases, id: \.self) { model in Text(model.title).tag(model) }
        }
        .pickerStyle(.segmented)
        .labelsHidden()
    }

    private var reportTools: some View {
        HStack(spacing: 12) {
            Picker("Tipo de reunión", selection: $controller.format) {
                ForEach(MeetingFormat.allCases, id: \.self) { format in Text(format.title).tag(format) }
            }
            .labelsHidden()
            .fixedSize()
            Button(showsVideo ? "Ocultar video" : "Ver video", systemImage: showsVideo ? "sidebar.right" : "play.rectangle",
                   action: toggleVideo)
                .help(showsVideo ? "Ocultar el reproductor" : "Mostrar el reproductor")
            if let report = controller.report {
                Button("Copiar informe", systemImage: "doc.on.doc") {
                    NSPasteboard.general.clearContents()
                    NSPasteboard.general.setString(report.markdown, forType: .string)
                }
                .help("Copiar informe como Markdown")
            }
        }
        .labelStyle(.iconOnly)
        .buttonStyle(.borderless)
    }

    private func document(_ report: MeetingReport) -> some View {
        let match = reveal?.reportItem(in: report.selection)
        return ScrollViewReader { scroll in
            ScrollView {
                LazyVStack(alignment: .leading, spacing: 23) {
                    if report.sections.isEmpty {
                        Text("No hay puntos respaldados por las fuentes.")
                            .foregroundStyle(.secondary)
                    }
                    ForEach(report.sections) { section in
                        VStack(alignment: .leading, spacing: 10) {
                            Text(section.title)
                                .font(.system(size: 19, weight: .semibold))
                                .accessibilityAddTraits(.isHeader)
                            ForEach(section.items) { item in
                                itemRow(item, selection: report.selection)
                                    .background {
                                        if match == item.id {
                                            RoundedRectangle(cornerRadius: 6)
                                                .fill(Color.accentColor.opacity(0.15))
                                                .padding(-4)
                                        }
                                    }
                                    .id(item.id)
                            }
                        }
                    }
                }
                .padding(.horizontal, 22)
                .padding(.vertical, 21)
                .frame(maxWidth: 680, alignment: .leading)
                .frame(maxWidth: .infinity, alignment: .center)
            }
            .task(id: match == nil ? nil : reveal?.id) {
                guard let match else { return }
                await Task.yield()
                guard !Task.isCancelled else { return }
                scroll.scrollTo(match, anchor: .center)
            }
        }
        .background(Color(nsColor: .textBackgroundColor))
        .clipShape(.rect(cornerRadius: 10))
        .overlay {
            RoundedRectangle(cornerRadius: 10)
                .strokeBorder(Color(nsColor: .separatorColor).opacity(0.55), lineWidth: 1)
                .allowsHitTesting(false)
        }
        .id(controller.selection)
    }

    @ViewBuilder
    private var controls: some View {
        if let progress = controller.progress {
            HStack {
                ProgressView().controlSize(.small)
                Text(progress).font(.callout)
                Spacer(minLength: 4)
                Button("Cancelar", action: controller.cancel)
            }
        } else if controller.checking {
            ProgressView("Comprobando Ollama…").controlSize(.small)
        } else if let connection = controller.connectionError {
            Text(connection).font(.callout).foregroundStyle(.secondary)
            HStack {
                if let url = NSWorkspace.shared.urlForApplication(withBundleIdentifier: "com.electron.ollama") {
                    Button("Abrir Ollama") { NSWorkspace.shared.open(url) }
                } else {
                    Link("Obtener Ollama", destination: URL(string: "https://ollama.com/download/mac")!)
                }
                Button("Comprobar") { Task { await controller.checkOllama() } }
            }
        } else if controller.installed.contains(controller.model) {
            if let report = controller.report {
                HStack {
                    Text("Borrador · \(recordingTimestamp(report.generationSeconds)) de generación")
                        .foregroundStyle(.secondary)
                    Spacer(minLength: 4)
                    Button("Volver a generar", systemImage: "arrow.clockwise", action: controller.generate)
                        .buttonStyle(.borderless)
                }
                .font(.caption)
            } else {
                Button("Generar informe", systemImage: "sparkles", action: controller.generate)
                    .buttonStyle(.borderedProminent)
            }
        } else {
            Button("Descargar modelo (\(controller.model.downloadSize))", systemImage: "arrow.down.circle",
                   action: controller.download)
            Button("Comprobar modelos") { Task { await controller.checkOllama() } }
                .buttonStyle(.link)
        }
    }

    private func itemRow(_ item: ReportItem, selection: ReportSelection) -> some View {
        VStack(alignment: .leading, spacing: 4) {
            HStack(alignment: .firstTextBaseline, spacing: 12) {
                if item.kind == .action {
                    Toggle(isOn: Binding(get: { item.completed == true }, set: {
                        controller.setCompleted($0, item: item.id, selection: selection)
                    })) {
                        Text(item.text)
                            .lineSpacing(3)
                            .fixedSize(horizontal: false, vertical: true)
                    }
                    .toggleStyle(.checkbox)
                } else {
                    HStack(alignment: .firstTextBaseline, spacing: 9) {
                        Text("•").accessibilityHidden(true)
                        Text(item.text)
                            .lineSpacing(3)
                            .fixedSize(horizontal: false, vertical: true)
                            .textSelection(.enabled)
                    }
                }
                if !item.evidence.isEmpty {
                    Spacer(minLength: 0)
                    sourcesButton(item)
                }
            }
            if !item.taskDetails.isEmpty {
                Text(item.taskDetails.joined(separator: " · "))
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .padding(.leading, item.kind == .action ? 20 : 15)
            }
        }
        .font(.system(size: 14))
    }

    private func sourcesButton(_ item: ReportItem) -> some View {
        Button("Fuentes", systemImage: "link") {
            controller.openSources = item.id
        }
        .labelStyle(.iconOnly)
        .buttonStyle(.borderless)
        .foregroundStyle(.secondary)
        .font(.caption)
        .help("Consultar fuentes de este punto")
        .popover(isPresented: Binding(get: { controller.openSources == item.id }, set: { shown in
            if !shown, controller.openSources == item.id { controller.openSources = nil }
        }), arrowEdge: .trailing) {
            VStack(alignment: .leading, spacing: 12) {
                Text("Fuentes").font(.headline)
                ScrollView {
                    VStack(alignment: .leading, spacing: 12) {
                        ForEach(item.evidence) { source in
                            HStack(alignment: .firstTextBaseline, spacing: 9) {
                                Button(recordingTimestamp(source.seconds)) {
                                    controller.openSources = nil
                                    seek(source.seconds)
                                }
                                .buttonStyle(.link)
                                .monospacedDigit()
                                .help("Ir a \(recordingTimestamp(source.seconds))")
                                Text(source.text).textSelection(.enabled)
                            }
                        }
                    }
                    .frame(maxWidth: .infinity, alignment: .leading)
                }
                .frame(maxHeight: 255)
                .fixedSize(horizontal: false, vertical: true)
            }
            .padding(15)
            .frame(width: 320)
        }
    }
}

@MainActor
final class ReportController: ObservableObject {
    let files: RecordingFiles
    @Published var model: ReportModel = .four
    @Published var format: MeetingFormat = .daily
    @Published var openSources: UUID?
    @Published private(set) var installed: Set<ReportModel> = []
    @Published private(set) var checking = false
    @Published private(set) var connectionError: String?
    @Published private(set) var progress: String?
    @Published private(set) var message: String?
    @Published private var reports: [ReportSelection: MeetingReport] = [:]

    private var work: Task<Void, Never>?
    private let client = OllamaClient()

    var selection: ReportSelection { ReportSelection(model: model, format: format) }
    var report: MeetingReport? { reports[selection] }

    init(files: RecordingFiles) {
        self.files = files
    }

    func loadSavedReport() {
        message = nil
        openSources = nil
        do {
            reports[selection] = try files.readReport(selection)
        } catch {
            message = "No se pudo abrir el informe guardado. \(error.localizedDescription)"
        }
    }

    func setCompleted(_ completed: Bool, item: UUID, selection: ReportSelection) {
        guard var report = reports[selection], report.setCompleted(completed, for: item) else { return }
        do {
            try files.writeReport(report)
            reports[selection] = report
            message = nil
        } catch {
            message = "No se pudo guardar el estado de la tarea. \(error.localizedDescription)"
        }
    }

    func checkOllama() async {
        guard !checking else { return }
        checking = true
        defer { checking = false }
        do {
            installed = Set(try await client.installedModels().keys)
            connectionError = nil
        } catch {
            guard !Task.isCancelled else { return }
            installed = []
            connectionError = error.localizedDescription
        }
    }

    func download() {
        guard work == nil else { return }
        let model = model
        message = nil
        progress = "Solicitando \(model.title) a Ollama…"
        work = Task { [weak self, client] in
            defer { self?.endWork() }
            do {
                try await client.pull(model) { [weak self] text in
                    await self?.updateProgress(text)
                }
                try Task.checkCancellation()
                await self?.checkOllama()
            } catch {
                if !Task.isCancelled { self?.message = error.localizedDescription }
            }
        }
    }

    func generate() {
        guard work == nil else { return }
        let selection = selection
        message = nil
        progress = "Preparando las notas y la transcripción…"
        work = Task { [weak self, files, client] in
            defer { self?.endWork() }
            do {
                var report = try await MeetingReportGenerator(client: client)
                    .generate(files: files, selection: selection) { [weak self] text in
                        await self?.updateProgress("\(selection.model.title) · \(text)")
                    }
                try Task.checkCancellation()
                if let previous = self?.reports[selection] {
                    report.keepCompletedTasks(from: previous)
                }
                try files.writeReport(report)
                self?.reports[selection] = report
            } catch {
                if !Task.isCancelled { self?.message = error.localizedDescription }
            }
        }
    }

    func cancel() {
        work?.cancel()
    }

    private func updateProgress(_ text: String) {
        progress = text
    }

    private func endWork() {
        work = nil
        progress = nil
    }

    deinit { work?.cancel() }
}
