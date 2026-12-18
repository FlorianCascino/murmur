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
