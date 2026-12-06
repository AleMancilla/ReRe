import Foundation

struct OllamaClient: Sendable {
    struct InstalledModel: Decodable, Sendable {
        let name: String
        let digest: String?
        let remoteHost: String?
        let remoteModel: String?

        enum CodingKeys: String, CodingKey {
            case name, digest
            case remoteHost = "remote_host"
            case remoteModel = "remote_model"
        }
    }

    private struct ModelList: Decodable {
        let models: [InstalledModel]
    }

    private struct Status: Decodable {
        let status: String?
        let error: String?
        let digest: String?
        let completed: Int64?
    }

    private struct ChatResponse: Decodable {
        struct Message: Decodable {
            let content: String
        }

        let message: Message
        let done: Bool
        let doneReason: String?

        enum CodingKeys: String, CodingKey {
            case message, done
            case doneReason = "done_reason"
        }
    }

    private struct StructuredReport: Decodable {
        struct Entry: Decodable {
            let text: String
            let sources: [String]
            let owner: String?
            let deadline: String?
        }

        struct Topic: Decodable {
            let title: String
            let items: [Entry]
        }

        let objetivo: [Entry]
        let temas: [Topic]
        let avances: [Entry]
        let acuerdos: [Entry]
        let tareas: [Entry]
        let bloqueos: [Entry]
        let investigacion: [Entry]
        let porConfirmar: [Entry]

        enum CodingKeys: String, CodingKey {
            case objetivo, temas, avances, acuerdos, tareas, bloqueos, investigacion
            case porConfirmar = "por_confirmar"
        }

        var draft: ReportDraft {
            let groups: [(ReportKind, String?, [Entry])] = [
                (.summary, nil, objetivo)
            ] + temas.map { (.topic, $0.title, $0.items) } + [
                (.progress, nil, avances), (.decision, nil, acuerdos), (.action, nil, tareas),
                (.blocker, nil, bloqueos), (.research, nil, investigacion), (.open, nil, porConfirmar)
            ]
            return ReportDraft(items: groups.flatMap { kind, topic, entries in
                entries.map { entry in
                    ReportDraft.Point(kind: kind, text: entry.text, owner: entry.owner,
                                      deadline: entry.deadline, topic: topic, sources: entry.sources)
                }
            })
        }
    }

    private final class LoopbackDelegate: NSObject, URLSessionTaskDelegate {
        func urlSession(_ session: URLSession, task: URLSessionTask, willPerformHTTPRedirection response: HTTPURLResponse,
                        newRequest request: URLRequest, completionHandler: @escaping @Sendable (URLRequest?) -> Void) {
            completionHandler(nil)
        }
    }

    private static let session: URLSession = {
        let config = URLSessionConfiguration.ephemeral
        config.connectionProxyDictionary = [
            "HTTPEnable": 0, "HTTPSEnable": 0, "SOCKSEnable": 0, "ProxyAutoConfigEnable": 0
        ]
        config.timeoutIntervalForRequest = 360
        config.timeoutIntervalForResource = 3_600
        return URLSession(configuration: config, delegate: LoopbackDelegate(), delegateQueue: nil)
    }()

    func installedModels() async throws -> [ReportModel: InstalledModel] {
        var request = URLRequest(url: endpoint("tags"), timeoutInterval: 4)
        request.cachePolicy = .reloadIgnoringLocalCacheData
        let data = try await fetch(request)
        guard let result = try? JSONDecoder().decode(ModelList.self, from: data) else {
            throw ReportError.service("El servicio local no devolvió una lista válida de modelos de Ollama.")
        }
        var installed: [ReportModel: InstalledModel] = [:]
        for entry in result.models {
            guard entry.remoteHost?.isEmpty ?? true, entry.remoteModel?.isEmpty ?? true,
                  let model = ReportModel(rawValue: entry.name) else { continue }
            installed[model] = entry
        }
        return installed
    }

    func pull(_ model: ReportModel, progress: @Sendable (String) async -> Void) async throws {
        let request = try post("pull", body: ["model": model.rawValue, "stream": true])
        do {
            let (bytes, response) = try await Self.session.bytes(for: request)
            guard let http = response as? HTTPURLResponse, http.statusCode == 200 else {
                throw ReportError.service("Ollama rechazó la descarga del modelo.")
            }
            var layers: [String: Int64] = [:]
            var displayed = ""
            for try await line in bytes.lines {
                try Task.checkCancellation()
                let event = try JSONDecoder().decode(Status.self, from: Data(line.utf8))
                if let error = event.error { throw ReportError.service(error) }
                if event.status == "success" { return }
                if let digest = event.digest, let completed = event.completed {
                    layers[digest] = completed
                }
                let count = layers.values.reduce(0, +)
                let label = count > 0
                    ? "Descargando \(model.title) · \(ByteCountFormatter.string(fromByteCount: count, countStyle: .file))"
                    : "Preparando la descarga de \(model.title)…"
                if label != displayed {
                    displayed = label
                    await progress(label)
                }
            }
            throw ReportError.service("Se interrumpió la descarga. Puedes reanudarla desde esta pestaña.")
        } catch let error as URLError {
            try Task.checkCancellation()
            throw serviceError(error)
        }
    }

    func report(model: ReportModel, instructions: String, input: String) async throws -> ReportDraft {
        let properties: [String: Any] = [
            "text": ["type": "string"],
            "sources": ["type": "array", "items": ["type": "string"], "minItems": 1]
        ]
        let nullable = ["type": ["string", "null"]]
        let point: [String: Any] = [
            "type": "object",
            "additionalProperties": false,
            "required": ["text", "sources"],
            "properties": properties
        ]
        let task: [String: Any] = [
            "type": "object", "additionalProperties": false,
            "required": ["text", "sources", "owner", "deadline"],
            "properties": properties.merging(["owner": nullable, "deadline": nullable]) { _, value in value }
        ]
        let list: [String: Any] = ["type": "array", "items": point]
        let tasks: [String: Any] = ["type": "array", "items": task]
        let group: [String: Any] = [
            "type": "object", "additionalProperties": false,
            "required": ["title", "items"],
            "properties": ["title": ["type": "string"], "items": list]
        ]
        let sections: [String: Any] = [
            "objetivo": ["type": "array", "items": point, "maxItems": 2],
            "temas": ["type": "array", "items": group],
            "avances": list, "acuerdos": list, "tareas": tasks,
            "bloqueos": list, "investigacion": tasks, "por_confirmar": list
        ]
        let schema: [String: Any] = [
            "type": "object", "additionalProperties": false,
            "required": ["objetivo", "temas", "avances", "acuerdos", "tareas", "bloqueos", "investigacion", "por_confirmar"],
            "properties": sections
        ]
        let request = try post("chat", body: [
            "model": model.rawValue,
            "messages": [["role": "system", "content": instructions],
                         ["role": "user", "content": input]],
            "format": schema, "stream": false, "think": false, "keep_alive": "45s",
            "options": ["temperature": 0, "num_ctx": 8192, "num_predict": 2048]
        ])
        let data = try await fetch(request)
        guard let response = try? JSONDecoder().decode(ChatResponse.self, from: data) else {
            throw ReportError.invalidResponse
        }
        guard response.done, response.doneReason != "length" else { throw ReportError.incompleteResponse }
        guard let report = try? JSONDecoder().decode(StructuredReport.self, from: Data(response.message.content.utf8)) else {
            throw ReportError.invalidResponse
        }
        return report.draft
    }

    private func post(_ path: String, body: [String: Any]) throws -> URLRequest {
        var request = URLRequest(url: endpoint(path))
        request.httpMethod = "POST"
        request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        request.httpBody = try JSONSerialization.data(withJSONObject: body)
        return request
    }

    private func endpoint(_ path: String) -> URL {
        URL(string: "http://127.0.0.1:11434/api/\(path)")!
    }

    private func fetch(_ request: URLRequest) async throws -> Data {
        do {
            let (data, response) = try await Self.session.data(for: request)
            guard let http = response as? HTTPURLResponse, http.statusCode == 200 else {
                let message = (try? JSONDecoder().decode(Status.self, from: data))?.error
                throw ReportError.service(message ?? "Ollama devolvió un error al procesar la solicitud.")
            }
            return data
        } catch let error as URLError {
            try Task.checkCancellation()
            throw serviceError(error)
        }
    }

    private func serviceError(_ error: URLError) -> ReportError {
        switch error.code {
        case .cannotConnectToHost, .cannotFindHost, .networkConnectionLost, .notConnectedToInternet:
            .service("Ollama no está disponible. Ábrelo y vuelve a comprobar la conexión local.")
        case .timedOut:
            .service("Ollama tardó demasiado en responder. Vuelve a intentarlo.")
        default:
            .service("Error de conexión con Ollama. \(error.localizedDescription)")
        }
    }
}
