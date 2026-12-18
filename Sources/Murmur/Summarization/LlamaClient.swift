import Foundation

/// Talks to a llama.cpp server (`llama service`, `llama-server`, or anything else
/// with the OpenAI-compatible /v1 API) running on this Mac.
struct LlamaClient {
    var baseURL: URL
    var apiKey: String?

    struct ModelInfo: Identifiable, Hashable {
        var id: String
        var status: String?
        var failed = false
        var acceptsAudio = false
    }

    enum ClientError: LocalizedError {
        case server(String)
        case notRunning(URL)
        var errorDescription: String? {
            switch self {
            case .server(let m): return m
            case .notRunning(let u): return "No llama.cpp server answered at \(u.absoluteString). Start it in Settings › Summary model."
            }
        }
    }

    private func request(_ path: String) -> URLRequest {
        var r = URLRequest(url: baseURL.appendingPathComponent(path))
        if let apiKey, !apiKey.isEmpty { r.setValue("Bearer \(apiKey)", forHTTPHeaderField: "Authorization") }
        return r
    }

    /// Lists models. A llama.cpp router (`llama service`) answers on /models with every GGUF
    /// in its cache and whether it is loaded; a single-model server only on /v1/models.
    func listModels() async throws -> [ModelInfo] {
        var data: Data?
        for path in ["models", "v1/models"] {
            var r = request(path)
            r.timeoutInterval = 5
            guard let (d, resp) = try? await URLSession.shared.data(for: r) else { throw ClientError.notRunning(baseURL) }
            if let http = resp as? HTTPURLResponse, http.statusCode == 200 { data = d; break }
        }
        guard let data else { throw ClientError.server("The server at \(baseURL.absoluteString) did not return a model list.") }
        let obj = try JSONSerialization.jsonObject(with: data) as? [String: Any]
        let list = (obj?["data"] as? [[String: Any]]) ?? (obj?["models"] as? [[String: Any]]) ?? []
        return list.compactMap { m in
            guard let id = (m["id"] as? String) ?? (m["model"] as? String) ?? (m["name"] as? String) else { return nil }
            var status: String?
            var failed = false
            if let s = m["status"] as? [String: Any] {
                status = s["value"] as? String
                failed = s["failed"] as? Bool ?? false
            } else { status = m["status"] as? String }
            let inputs = (m["architecture"] as? [String: Any])?["input_modalities"] as? [String] ?? []
            return ModelInfo(id: id, status: status, failed: failed, acceptsAudio: inputs.contains("audio"))
        }
    }

    /// Router only: asks the server to load a model. Returns false on servers without a router.
    func loadModel(_ model: String) async throws -> Bool {
        try await post("models/load", ["model": model])
    }

    /// Router only: unloads a model and waits until its memory is free.
    func unloadModel(_ model: String) async throws -> Bool {
        try await post("models/unload?wait=1", ["model": model])
    }

    private func post(_ path: String, _ body: [String: Any]) async throws -> Bool {
        var r = URLRequest(url: URL(string: path, relativeTo: baseURL.appendingPathComponent(""))!.absoluteURL)
        if let apiKey, !apiKey.isEmpty { r.setValue("Bearer \(apiKey)", forHTTPHeaderField: "Authorization") }
        r.httpMethod = "POST"
        r.timeoutInterval = 120
        r.setValue("application/json", forHTTPHeaderField: "Content-Type")
        r.httpBody = try JSONSerialization.data(withJSONObject: body)
        let (data, resp): (Data, URLResponse)
        do { (data, resp) = try await URLSession.shared.data(for: r) } catch { throw ClientError.notRunning(baseURL) }
        let status = (resp as? HTTPURLResponse)?.statusCode ?? 0
        if status == 404 || status == 405 { return false }   // not a router
        if status >= 400 {
            throw ClientError.server(Self.errorMessage(String(decoding: data, as: UTF8.self)) ?? "HTTP \(status) from \(path)")
        }
        return true
    }

    /// Vectors for search (OpenAI-style /v1/embeddings). The model must run with --embedding.
    func embed(_ texts: [String], model: String) async throws -> [[Float]] {
        var r = request("v1/embeddings")
        r.httpMethod = "POST"
        r.timeoutInterval = 300
        r.setValue("application/json", forHTTPHeaderField: "Content-Type")
        var body: [String: Any] = ["input": texts]
        if !model.isEmpty { body["model"] = model }
        r.httpBody = try JSONSerialization.data(withJSONObject: body)
        let (data, resp): (Data, URLResponse)
        do { (data, resp) = try await URLSession.shared.data(for: r) } catch { throw ClientError.notRunning(baseURL) }
        let status = (resp as? HTTPURLResponse)?.statusCode ?? 0
        if status >= 400 {
            let msg = Self.errorMessage(String(decoding: data, as: UTF8.self)) ?? "HTTP \(status)"
            throw ClientError.server("Embeddings failed: \(msg). Start the embedding model with --embedding.")
        }
        let obj = try JSONSerialization.jsonObject(with: data) as? [String: Any]
        let items = (obj?["data"] as? [[String: Any]]) ?? []
        let sorted = items.sorted { ($0["index"] as? Int ?? 0) < ($1["index"] as? Int ?? 0) }
        let vectors = sorted.compactMap { item -> [Float]? in
            (item["embedding"] as? [NSNumber])?.map { $0.floatValue }
        }
        guard vectors.count == texts.count else { throw ClientError.server("The server returned \(vectors.count) vectors for \(texts.count) passages.") }
        return vectors
    }

    /// Streams the answer. `onText` gets the visible text so far (reasoning removed).
    func chat(model: String?, system: String, user: String, temperature: Double = 0.3,
              onText: @escaping @MainActor (String) -> Void) async throws -> String {
        var r = request("v1/chat/completions")
        r.httpMethod = "POST"
        r.setValue("application/json", forHTTPHeaderField: "Content-Type")
        r.timeoutInterval = 1800
        var body: [String: Any] = [
            "messages": [["role": "system", "content": system], ["role": "user", "content": user]],
            "stream": true,
            "temperature": temperature,
            "cache_prompt": true,
        ]
        if let model, !model.isEmpty { body["model"] = model }
        r.httpBody = try JSONSerialization.data(withJSONObject: body)

        let bytes: URLSession.AsyncBytes
        let response: URLResponse
        do { (bytes, response) = try await URLSession.shared.bytes(for: r) } catch { throw ClientError.notRunning(baseURL) }
        if let http = response as? HTTPURLResponse, http.statusCode >= 400 {
            var text = ""
            for try await line in bytes.lines { text += line }
            throw ClientError.server(Self.errorMessage(text) ?? "The llama.cpp server returned HTTP \(http.statusCode).")
        }

        var raw = ""
        for try await line in bytes.lines {
            try Task.checkCancellation()
            guard line.hasPrefix("data:") else { continue }
            let payload = line.dropFirst(5).trimmingCharacters(in: .whitespaces)
            if payload == "[DONE]" { break }
            guard let data = payload.data(using: .utf8),
                  let obj = try? JSONSerialization.jsonObject(with: data) as? [String: Any] else { continue }
            if let err = obj["error"] { throw ClientError.server(String(describing: err)) }
            guard let choice = (obj["choices"] as? [[String: Any]])?.first,
                  let delta = choice["delta"] as? [String: Any],
                  let piece = delta["content"] as? String, !piece.isEmpty else { continue }
            raw += piece
            let visible = Self.stripReasoning(raw)
            await onText(visible)
        }
        return Self.stripReasoning(raw).trimmingCharacters(in: .whitespacesAndNewlines)
    }

    /// Sends audio to an audio model (OpenAI-style /v1/audio/transcriptions). Falls back to
    /// /v1/chat/completions with an input_audio part on servers without that endpoint.
    func transcribe(wav: Data, model: String?, prompt: String) async throws -> String {
        let boundary = "murmur-\(UUID().uuidString)"
        var r = request("v1/audio/transcriptions")
        r.httpMethod = "POST"
        r.timeoutInterval = 3 * 3600
        r.setValue("multipart/form-data; boundary=\(boundary)", forHTTPHeaderField: "Content-Type")
        var body = Data()
        func field(_ name: String, _ value: String) {
            body.append("--\(boundary)\r\nContent-Disposition: form-data; name=\"\(name)\"\r\n\r\n\(value)\r\n".data(using: .utf8)!)
        }
        if let model, !model.isEmpty { field("model", model) }
        field("prompt", prompt)
        field("response_format", "json")
        field("temperature", "0")
        field("max_tokens", "32768")
        body.append("--\(boundary)\r\nContent-Disposition: form-data; name=\"file\"; filename=\"meeting.wav\"\r\nContent-Type: audio/wav\r\n\r\n".data(using: .utf8)!)
        body.append(wav)
        body.append("\r\n--\(boundary)--\r\n".data(using: .utf8)!)
        r.httpBody = body

        let (data, response): (Data, URLResponse)
        do { (data, response) = try await URLSession.shared.data(for: r) } catch { throw ClientError.notRunning(baseURL) }
        let status = (response as? HTTPURLResponse)?.statusCode ?? 0
        if status == 404 || status == 405 {
            return try await transcribeViaChat(wav: wav, model: model, prompt: prompt)
        }
        let text = String(decoding: data, as: UTF8.self)
        guard status < 400 else {
            throw ClientError.server(Self.errorMessage(text) ?? "The llama.cpp server returned HTTP \(status) for the audio.")
        }
        if let obj = try? JSONSerialization.jsonObject(with: data) as? [String: Any] {
            if let t = obj["text"] as? String { return t }
            if let choice = (obj["choices"] as? [[String: Any]])?.first,
               let m = choice["message"] as? [String: Any], let c = m["content"] as? String { return c }
        }
        return text
    }

    private func transcribeViaChat(wav: Data, model: String?, prompt: String) async throws -> String {
        var r = request("v1/chat/completions")
        r.httpMethod = "POST"
        r.timeoutInterval = 3 * 3600
        r.setValue("application/json", forHTTPHeaderField: "Content-Type")
        var body: [String: Any] = [
            "messages": [["role": "user", "content": [
                ["type": "input_audio", "input_audio": ["data": wav.base64EncodedString(), "format": "wav"]],
                ["type": "text", "text": prompt],
            ]]],
            "temperature": 0,
            "max_tokens": 32768,
        ]
        if let model, !model.isEmpty { body["model"] = model }
        r.httpBody = try JSONSerialization.data(withJSONObject: body)
        let (data, response): (Data, URLResponse)
        do { (data, response) = try await URLSession.shared.data(for: r) } catch { throw ClientError.notRunning(baseURL) }
        let text = String(decoding: data, as: UTF8.self)
        if let http = response as? HTTPURLResponse, http.statusCode >= 400 {
            throw ClientError.server(Self.errorMessage(text) ?? "The llama.cpp server returned HTTP \(http.statusCode) for the audio.")
        }
        guard let obj = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              let choice = (obj["choices"] as? [[String: Any]])?.first,
              let m = choice["message"] as? [String: Any], let c = m["content"] as? String
        else { throw ClientError.server("The audio model returned no transcript.") }
        return c
    }

    /// Removes <think>…</think> blocks that some models put in the answer.
    static func stripReasoning(_ s: String) -> String {
        var out = s
        while let open = out.range(of: "<think>") {
            if let close = out.range(of: "</think>", range: open.upperBound..<out.endIndex) {
                out.removeSubrange(open.lowerBound..<close.upperBound)
            } else {
                out.removeSubrange(open.lowerBound..<out.endIndex)  // still thinking
            }
        }
        return out.trimmingCharacters(in: .whitespacesAndNewlines)
    }

    private static func errorMessage(_ body: String) -> String? {
        guard let data = body.data(using: .utf8),
              let obj = try? JSONSerialization.jsonObject(with: data) as? [String: Any] else { return nil }
        if let e = obj["error"] as? [String: Any] { return e["message"] as? String }
        return obj["error"] as? String
    }
}
