import Foundation

/// Finds the llama.cpp command line tool and starts its background service.
enum LlamaService {
    static var candidatePaths: [String] {
        let home = FileManager.default.homeDirectoryForCurrentUser.path
        return [
            "\(home)/.llama-app/llama",
            "/opt/homebrew/bin/llama",
            "/usr/local/bin/llama",
        ]
    }

    /// The address of the running `llama service`, from ~/.config/llama.cpp/service.json.
    static func runningServiceURL() -> URL? {
        let file = FileManager.default.homeDirectoryForCurrentUser
            .appendingPathComponent(".config/llama.cpp/service.json")
        guard let data = try? Data(contentsOf: file),
              let obj = try? JSONSerialization.jsonObject(with: data) as? [String: Any] else { return nil }
        if let s = obj["url"] as? String, let u = URL(string: s) {
            // 0.0.0.0 means "all interfaces"; connect via loopback.
            return URL(string: s.replacingOccurrences(of: "0.0.0.0", with: "127.0.0.1")) ?? u
        }
        if let port = obj["port"] as? Int { return URL(string: "http://127.0.0.1:\(port)") }
        return nil
    }

    /// `llama service` listens on 9931 by default; plain llama-server on 8080.
    static let defaultURLs = ["http://127.0.0.1:9931", "http://127.0.0.1:8080"]

    static func detectBinary() -> String? {
        candidatePaths.first { FileManager.default.isExecutableFile(atPath: $0) }
    }

    /// Runs `llama service start` and returns the address it reports, if any.
    static func start(binary: String, extraArgs: [String] = []) async throws -> URL? {
        let output = try await run(binary, ["service", "start"] + extraArgs)
        return firstURL(in: output)
    }

    static func status(binary: String) async -> String {
        (try? await run(binary, ["service", "status"])) ?? "unknown"
    }

    static func stop(binary: String) async {
        _ = try? await run(binary, ["service", "stop"])
    }

    static func firstURL(in text: String) -> URL? {
        guard let range = text.range(of: #"https?://[0-9A-Za-z\.\-]+:\d+"#, options: .regularExpression) else { return nil }
        return URL(string: String(text[range]))
    }

    private static func run(_ binary: String, _ args: [String]) async throws -> String {
        try await withCheckedThrowingContinuation { cont in
            let p = Process()
            p.executableURL = URL(fileURLWithPath: binary)
            p.arguments = args
            let pipe = Pipe()
            p.standardOutput = pipe
            p.standardError = pipe
            p.terminationHandler = { _ in
                let data = pipe.fileHandleForReading.readDataToEndOfFile()
                cont.resume(returning: String(decoding: data, as: UTF8.self))
            }
            do { try p.run() } catch { cont.resume(throwing: error) }
        }
    }
}
